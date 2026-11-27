import AVFoundation
import AppKit
import ScreenCaptureKit

/// Records one window with ScreenCaptureKit (no system cursor) into a .mov,
/// and remembers when each changed frame arrived.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var writer: AVAssetWriter!
    private var input: AVAssetWriterInput!
    private var stream: SCStream?
    private let lock = NSLock()
    private var firstPTS: Double?
    private var stopped = false
    private var frameTimes: [Double] = []
    /// Set when the stream stops by itself (e.g. the window closed); stop() still returns what was captured.
    private(set) var streamError: Error?

    let window: SCWindow
    let scale: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int

    /// Lists visible app windows and asks which one to record.
    static func pick() async -> SCWindow {
        let wins = await visibleWindows().sorted { ($0.owningApplication?.applicationName ?? "") < ($1.owningApplication?.applicationName ?? "") }
        guard !wins.isEmpty else { fail("No visible windows to record.") }
        for (i, w) in wins.enumerated() {
            print(String(format: "%3d  %@ — %@ (%dx%d)", i + 1, w.owningApplication?.applicationName ?? "?", w.title ?? "", Int(w.frame.width), Int(w.frame.height)))
        }
        print("Window number: ", terminator: ""); fflush(stdout)
        guard let n = readLine().flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), wins.indices.contains(n - 1) else { fail("No window picked.") }
        return wins[n - 1]
    }

    private static func visibleWindows() async -> [SCWindow] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            fail("No screen recording permission. Allow your terminal in System Settings > Privacy & Security > Screen & System Audio Recording, then restart it.")
        }
        let me = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter {
            $0.frame.width > 100 && $0.frame.height > 100 && $0.windowLayer == 0 && $0.owningApplication != nil
                && $0.owningApplication?.processID != me
        }
    }

    static func find(_ query: String) async -> SCWindow {
        let q = query.lowercased()
        let hits = await visibleWindows().filter {
            ($0.owningApplication?.applicationName.lowercased().contains(q) ?? false) || ($0.title?.lowercased().contains(q) ?? false)
        }
        guard let w = hits.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            fail("No visible window matching \"\(query)\". Run `demorec record` without a name to pick one.")
        }
        return w
    }

    /// Picker-provided filter: capturing with it needs no Screen Recording permission.
    private var filter: SCContentFilter?

    init(window: SCWindow, filter: SCContentFilter? = nil) {
        self.window = window
        self.filter = filter
        scale = NSScreen.screens.first(where: { $0.frame.intersects(window.frame) })?.backingScaleFactor ?? 2
        pixelWidth = Int(window.frame.width * scale) / 2 * 2
        pixelHeight = Int(window.frame.height * scale) / 2 * 2
    }

    var appName: String { window.owningApplication?.applicationName ?? "" }
    var started: Bool { lock.lock(); defer { lock.unlock() }; return firstPTS != nil }

    func start(to url: URL) async throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: pixelWidth,
            AVVideoHeightKey: pixelHeight,
            // The real-time encoder ignores the bitrate alone; the quality key is what keeps text crisp.
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.9, AVVideoAverageBitRateKey: 80_000_000],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)

        let cfg = SCStreamConfiguration()
        cfg.width = pixelWidth
        cfg.height = pixelHeight
        cfg.showsCursor = false
        cfg.captureResolution = .best
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.queueDepth = 8
        let s = SCStream(filter: filter ?? SCContentFilter(desktopIndependentWindow: window), configuration: cfg, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "capture"))
            try await s.startCapture()
        } catch { throw DemorecError("Could not start capture: \(error.localizedDescription)") }
        stream = s
    }

    /// Stops and returns the first frame's host time and all frame times relative to it.
    func stop() async throws -> (first: Double, frames: [Double]) {
        lock.withLock { stopped = true }
        try? await stream?.stopCapture()
        let (first, frames) = lock.withLock { (firstPTS, frameTimes) }
        guard let first else { throw DemorecError(streamError.map { "Capture stopped: \($0.localizedDescription)" } ?? "No frames captured.") }
        input.markAsFinished()
        await writer.finishWriting()
        return (first, frames.map { $0 - first })
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, CMSampleBufferGetImageBuffer(sb) != nil,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        lock.lock(); defer { lock.unlock() }
        if stopped { return }
        if firstPTS == nil {
            writer.startWriting()
            writer.startSession(atSourceTime: pts)
            firstPTS = pts.seconds
        }
        frameTimes.append(pts.seconds)
        if input.isReadyForMoreMediaData { input.append(sb) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { lock.withLock { streamError = error } }
}

/// Finds the lit screen inside a Simulator window (metal ring, black bezel, then screen).
/// Returns the screen rect in pixels, using the device aspect ratio for the height.
func detectScreen(in video: URL, aspect: Double) -> Rect? {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
    guard let img = try? gen.copyCGImage(at: CMTime(value: 1, timescale: 4), actualTime: nil) else { return nil }
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Buffer row 0 is the top of the image.
    func bright(_ x: Int, _ y: Int) -> Bool {
        let i = (y * w + x) * 4
        return px[i + 3] > 128 && (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3 >= 14
    }
    func edge(_ idx: [Int], _ isBright: (Int) -> Bool) -> Int? {
        var seenBright = false, dark = 0, armed = false
        for i in idx {
            if isBright(i) {
                if armed { return i }
                seenBright = true; dark = 0
            } else if seenBright {
                dark += 1
                if dark >= 6 { armed = true }
            }
        }
        return nil
    }
    let midY = h / 2, midX = w / 2
    guard let left = edge(Array(0..<midX), { bright($0, midY) }),
          let right = edge(Array((midX..<w).reversed()), { bright($0, midY) }),
          let bottom = edge(Array((midY..<h).reversed()), { bright(midX, $0) }) else { return nil }
    let sw = Double(right - left + 1)
    let sh = sw / aspect
    let top = Double(bottom + 1) - sh
    guard top >= 0, sw > Double(w) / 2 else { return nil }
    return Rect(x: Double(left), y: top, w: sw, h: sh)
}

/// Times (seconds from the first frame) where the picture inside `crop` visibly changes.
func changeTimes(in video: URL, crop: Rect?) -> [Double] {
    let asset = AVURLAsset(url: video)
    guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(out)
    reader.startReading()
    let size = track.naturalSize
    let r = crop.map { CGRect(x: $0.x, y: Double(size.height) - $0.y - $0.h, width: $0.w, height: $0.h) }
        ?? CGRect(origin: .zero, size: size)
    let bw = 40, bh = 88
    let ci = CIContext(options: [.workingColorSpace: NSNull()])
    var prev: [UInt8]? = nil, base: Double? = nil, times: [Double] = []
    var buf = [UInt8](repeating: 0, count: bw * bh * 4)
    while let sb = out.copyNextSampleBuffer() {
        guard let ib = CMSampleBufferGetImageBuffer(sb) else { continue }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        if base == nil { base = pts }
        let img = CIImage(cvPixelBuffer: ib).cropped(to: r)
            .transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY).concatenating(.init(scaleX: CGFloat(bw) / r.width, y: CGFloat(bh) / r.height)))
        ci.render(img, toBitmap: &buf, rowBytes: bw * 4, bounds: CGRect(x: 0, y: 0, width: bw, height: bh), format: .RGBA8, colorSpace: nil)
        if let p = prev {
            var sum = 0
            for i in stride(from: 0, to: buf.count, by: 4) { sum += abs(Int(buf[i]) - Int(p[i])) + abs(Int(buf[i + 1]) - Int(p[i + 1])) }
            if Double(sum) / Double(bw * bh * 2) > 0.4 { times.append(pts - base!) }
        }
        prev = buf
    }
    return times
}
