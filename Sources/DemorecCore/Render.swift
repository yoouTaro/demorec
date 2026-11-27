import AVFoundation
import AppKit
import CoreImage
import Foundation

public struct DemorecError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    init(_ m: String) { message = m }
}

private func arrowImage(height: CGFloat, black: Bool) -> (CIImage, CGPoint) {
    // Classic arrow, tip at (0,0), y down, ~19 units tall.
    let pts: [CGPoint] = [.init(x: 0, y: 0), .init(x: 0, y: 16), .init(x: 3.7, y: 12.6), .init(x: 6.3, y: 18.6),
                          .init(x: 8.7, y: 17.6), .init(x: 6.2, y: 11.8), .init(x: 11.2, y: 11.8)]
    let k = height / 19, pad: CGFloat = 14
    let w = Int(12 * k + pad * 2), h = Int(19 * k + pad * 2)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: pad, y: CGFloat(h) - pad)
    ctx.scaleBy(x: k, y: -k)
    let path = CGMutablePath()
    path.addLines(between: pts)
    path.closeSubpath()
    ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 6, color: CGColor(gray: 0, alpha: 0.45))
    ctx.addPath(path); ctx.setFillColor(CGColor(gray: black ? 0 : 1, alpha: 1)); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: black ? 1 : 0, alpha: 1)); ctx.setLineWidth(1.1); ctx.setLineJoin(.round); ctx.strokePath()
    return (CIImage(cgImage: ctx.makeImage()!), CGPoint(x: pad, y: CGFloat(h) - pad))
}

/// System or custom cursor scaled to `height` px. Hotspot is returned in the CIImage's bottom-left pixel space.
/// nil when the image can't be loaded (caller falls back to the arrow).
private func cursorBitmap(style st: Style, height: CGFloat) -> (CIImage, CGPoint)? {
    var image: NSImage?, spot = CGPoint.zero   // spot: fractions of the image, top-left origin
    func system(_ c: @autoclosure () -> NSCursor) {
        let cur = c()
        let im = cur.image
        guard im.size.width > 0, im.size.height > 0 else { return }
        image = im
        spot = CGPoint(x: cur.hotSpot.x / im.size.width, y: cur.hotSpot.y / im.size.height)
    }
    func onMain(_ f: () -> Void) { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }
    switch st.cursor {
    case "arrow-mac": onMain { system(NSCursor.arrow) }
    case "hand": onMain { system(NSCursor.pointingHand) }
    case "crosshair": onMain { system(NSCursor.crosshair) }
    case "ibeam": onMain { system(NSCursor.iBeam) }
    case "image":
        guard let p = st.cursorImage, let im = NSImage(contentsOfFile: (p as NSString).expandingTildeInPath),
              im.size.width > 0, im.size.height > 0 else { return nil }
        image = im
        let h = st.cursorHotspot ?? [0, 0]
        spot = CGPoint(x: h.count == 2 ? h[0] : 0, y: h.count == 2 ? h[1] : 0)
    default: return nil
    }
    guard let image else { return nil }
    // Draw only the largest representation, so the bitmap is as sharp as the source allows.
    guard let rep = image.representations.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) else { return nil }
    let one = NSImage(size: image.size)
    one.addRepresentation(rep)
    // Rasterize at source resolution (capped), then trim transparent padding so `height` is the content height.
    // Vector reps (SVG) report 0 pixels: rasterize those from the point size, up to ~1024.
    var pw = CGFloat(rep.pixelsWide), ph = CGFloat(rep.pixelsHigh)
    if pw < 1 || ph < 1 { let f = max(1, 1024 / max(image.size.width, image.size.height)); pw = image.size.width * f; ph = image.size.height * f }
    let scale = min(1, 2048 / max(pw, ph))
    let sw = max(Int((pw * scale).rounded()), 1), sh = max(Int((ph * scale).rounded()), 1)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let src = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                              space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    src.interpolationQuality = CGInterpolationQuality.high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: src, flipped: false)
    one.draw(in: CGRect(x: 0, y: 0, width: sw, height: sh), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let full = src.makeImage(), let data = src.data else { return nil }
    let px = data.bindMemory(to: UInt8.self, capacity: src.bytesPerRow * sh), bpr = src.bytesPerRow
    var minX = sw, maxX = -1, minY = sh, maxY = -1   // rows top-down (memory order)
    for y in 0..<sh { for x in 0..<sw where px[y * bpr + x * 4 + 3] >= 8 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    } }
    guard maxX >= minX, maxY >= minY else { return nil }
    let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    guard let cropped = full.cropping(to: box) else { return nil }
    let hx = min(max(spot.x * CGFloat(sw) - box.minX, 0), box.width), hy = min(max(spot.y * CGFloat(sh) - box.minY, 0), box.height)
    let w = max(Int((height * box.width / box.height).rounded()), 1), h = max(Int(height.rounded()), 1)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = CGInterpolationQuality.high
    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let cg = ctx.makeImage() else { return nil }
    return (CIImage(cgImage: cg), CGPoint(x: hx / box.width * CGFloat(w), y: (1 - hy / box.height) * CGFloat(h)))
}

private func hexColor(_ hex: String, alpha: CGFloat = 1) -> CGColor {
    var v: UInt64 = 0
    Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))).scanHexInt64(&v)
    return CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
}

private func ciColor(_ hex: String) -> CIColor { CIColor(cgColor: hexColor(hex)) }

/// Filled dot (stroke 0) or ring (stroke > 0), centered on the image origin.
private func dotImage(radius: CGFloat, color: CGColor, stroke: CGFloat = 0) -> CIImage {
    let s = Int(radius * 2 + stroke + 4)
    let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let r = CGRect(x: 2 + stroke / 2, y: 2 + stroke / 2, width: radius * 2, height: radius * 2)
    if stroke > 0 { ctx.setStrokeColor(color); ctx.setLineWidth(stroke); ctx.strokeEllipse(in: r) }
    else { ctx.setFillColor(color); ctx.fillEllipse(in: r) }
    return CIImage(cgImage: ctx.makeImage()!).transformed(by: .init(translationX: -CGFloat(s) / 2, y: -CGFloat(s) / 2))
}

/// Draws one output frame: background, rounded screen, dot, arrow, camera. Same code path for preview and export.
public final class Composer: @unchecked Sendable {
    public let track: Track
    private let lay: Layout
    private let canvas: CGRect
    private let bg: CIImage
    private let arrow: CIImage?, hot: CGPoint, dot: CIImage, ring: CIImage
    private let mask: CIImage?, shadow: CIImage?
    private let cropCI: CGRect
    private let click: String

    private static let ss: CGFloat = 3

    public init(session ses: Session, track: Track, sourceSize: CGSize) {
        self.track = track
        let st = ses.style ?? Style()
        let W = track.size.width, H = track.size.height
        lay = Layout(crop: ses.crop, sourceSize: sourceSize, size: track.size, padding: layoutPadding(ses))
        canvas = CGRect(x: 0, y: 0, width: W, height: H)
        let gr = Style.gradients[min(max(st.gradient, 0), Style.gradients.count - 1)]
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: H), "inputColor0": ciColor(gr.0),
            "inputPoint1": CIVector(x: W, y: 0), "inputColor1": ciColor(gr.1),
        ])!.outputImage!.cropped(to: canvas)
        switch st.background {
        case "none": bg = CIImage(color: .black).cropped(to: canvas)
        case "color": bg = CIImage(color: ciColor(st.color)).cropped(to: canvas)
        case "image":
            // Loaded once; aspect-fill. Falls back to the gradient when it can't be read.
            if let p = st.image, let im = CIImage(contentsOf: URL(fileURLWithPath: (p as NSString).expandingTildeInPath), options: [.applyOrientationProperty: true]),
               im.extent.width > 0, im.extent.height > 0 {
                let f = max(W / im.extent.width, H / im.extent.height)
                bg = im.transformed(by: .init(translationX: -im.extent.minX, y: -im.extent.minY)).transformed(by: .init(scaleX: f, y: f))
                    .transformed(by: .init(translationX: (W - im.extent.width * f) / 2, y: (H - im.extent.height * f) / 2)).cropped(to: canvas)
            } else { bg = gradient }
        default: bg = gradient
        }
        let k = min(W, H) / 1080   // cursor, click marks, shadow scale with the canvas
        // Drawn at 3x and scaled down per frame, so they stay sharp when the camera zooms in.
        click = st.click
        let ch = 62 * k * CGFloat(st.cursorSize) * Composer.ss
        (arrow, hot) = st.cursor == "hidden" ? (nil, .zero)
            : cursorBitmap(style: st, height: ch).map { ($0.0, $0.1) } ?? arrowImage(height: ch, black: st.cursor == "black")
        let cc = hexColor(st.clickColor, alpha: 0.85), cs = k * CGFloat(st.clickSize) * Composer.ss
        dot = dotImage(radius: 20 * cs, color: cc)
        ring = dotImage(radius: 36 * cs, color: hexColor(st.clickColor), stroke: 6 * cs)
        let rect = lay.phoneRect
        let none = st.background == "none"
        let r = st.radius ?? (none ? 0 : ses.radius ?? 0.012)
        mask = r > 0 ? CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: rect), "inputRadius": rect.width * CGFloat(r), "inputColor": CIColor.white,
        ])!.outputImage! : nil
        let sh = !none && st.shadow
        shadow = !sh ? nil : (mask ?? CIImage(color: .white).cropped(to: rect))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 22 * k])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.4)])
            .transformed(by: .init(translationX: 0, y: -14 * k)).cropped(to: canvas)
        cropCI = CGRect(x: lay.crop.x, y: Double(sourceSize.height) - lay.crop.y - lay.crop.h, width: lay.crop.w, height: lay.crop.h)
    }

    /// Canvas point (bottom-left origin, as shown at `outputTime`) -> source pixels (top-left origin). Inverse of the camera and `toCanvas`.
    public func sourcePoint(canvas p: CGPoint, outputTime: Double) -> CGPoint {
        let f = track.frame(at: outputTime)
        let x = (p.x - lay.W / 2) / f.zoom + f.cam.x, y = (p.y - lay.H / 2) / f.zoom + f.cam.y
        return CGPoint(x: lay.crop.x + Double((x - lay.ox) / (lay.cw * lay.s)) * lay.crop.w,
                       y: lay.crop.y + Double(1 - (y - lay.oy) / (lay.ch * lay.s)) * lay.crop.h)
    }

    /// Source pixels (top-left origin) -> canvas point (bottom-left origin) as shown at `outputTime`. Inverse of `sourcePoint`.
    public func canvasPoint(source p: CGPoint, outputTime: Double) -> CGPoint {
        let f = track.frame(at: outputTime)
        let c = lay.toCanvas(Double(p.x), Double(p.y))
        return CGPoint(x: (c.x - f.cam.x) * f.zoom + lay.W / 2, y: (c.y - f.cam.y) * f.zoom + lay.H / 2)
    }

    /// `source` is the full raw.mov frame (CIImage with origin at 0,0). Returns an image with extent = canvas.
    public func compose(source: CIImage, outputTime: Double) -> CIImage {
        let f = track.frame(at: outputTime)
        let cam = CGAffineTransform(translationX: -f.cam.x, y: -f.cam.y)
            .concatenating(.init(scaleX: f.zoom, y: f.zoom)).concatenating(.init(translationX: lay.W / 2, y: lay.H / 2))
        // The screen is resampled once (Lanczos, layout scale x zoom) straight into output space.
        let origin = CGPoint(x: lay.ox, y: lay.oy).applying(cam)
        let screen = source.cropped(to: cropCI)
            .transformed(by: CGAffineTransform(translationX: -cropCI.minX, y: -cropCI.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: lay.s * f.zoom, kCIInputAspectRatioKey: 1])
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
        var bgz = bg.transformed(by: cam)
        if let shadow { bgz = shadow.transformed(by: cam).composited(over: bgz) }
        var img = mask.map { screen.applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": bgz, "inputMaskImage": $0.transformed(by: cam)]) }
            ?? screen.cropped(to: lay.phoneRect.applying(cam)).composited(over: bgz)
        if f.cursorVisible {
            let p = f.cursor.applying(cam), k = f.zoom / Composer.ss
            func at(_ im: CIImage, _ sc: CGFloat) -> CIImage { im.transformed(by: CGAffineTransform(scaleX: sc, y: sc).concatenating(.init(translationX: p.x, y: p.y))) }
            if click == "dot" && f.dotAlpha > 0 {
                img = at(dot.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: f.dotAlpha)]), k).composited(over: img)
            } else if click == "ring" && f.sinceDown < 0.4 {
                let q = CGFloat(f.sinceDown / 0.4), grow = 0.3 + 0.7 * (1 - (1 - q) * (1 - q))
                img = at(ring.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1 - q)]), k * grow).composited(over: img)
            }
            if let arrow {
                img = arrow.transformed(by: CGAffineTransform(translationX: -hot.x, y: -hot.y)
                    .concatenating(.init(scaleX: k, y: k)).concatenating(.init(translationX: p.x, y: p.y))).composited(over: img)
            }
        }
        return img.cropped(to: canvas)
    }
}

public struct ExportCancelled: Error {}

/// Renders raw.mov + session.json in `dir` to final.mp4. `progress` gets 0...1. Throws instead of exiting.
/// When `isCancelled` returns true the partial file is deleted and ExportCancelled is thrown.
public func exportFinal(dir: URL, progress: (@Sendable (Double) -> Void)? = nil, isCancelled: (@Sendable () -> Bool)? = nil) throws -> URL {
    let ses: Session
    do { ses = try loadSession(in: dir) } catch { throw DemorecError("Missing or bad session.json in \(dir.path)") }
    let asset = AVURLAsset(url: dir.appendingPathComponent("raw.mov"))
    guard let vt = asset.tracks(withMediaType: .video).first else { throw DemorecError("Missing raw.mov in \(dir.path)") }
    let srcSize = vt.naturalSize
    let scale = max(ses.style?.scale ?? 1, 1)
    // Timing and springs are built at 1x, then scaled so a 2x canvas animates identically.
    let track = buildTrack(session: ses, sourceDuration: asset.duration.seconds, sourceSize: srcSize)
        .scaled(to: canvasSize(session: ses, sourceSize: srcSize, scale: scale))
    let composer = Composer(session: ses, track: track, sourceSize: srcSize)
    let W = Int(track.size.width), H = Int(track.size.height), fps = track.fps

    let reader = try AVAssetReader(asset: asset)
    let ro = AVAssetReaderTrackOutput(track: vt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(ro)
    reader.startReading()

    let outURL = dir.appendingPathComponent("final.mp4")
    try? FileManager.default.removeItem(at: outURL)
    let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: scale > 1 ? 60_000_000 : 30_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw DemorecError("Export failed: \(writer.error?.localizedDescription ?? "can't start writing")") }
    writer.startSession(atSourceTime: .zero)

    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let ci = CIContext(options: [.workingColorSpace: srgb])
    let canvas = CGRect(x: 0, y: 0, width: W, height: H)
    var srcImg: CIImage? = nil, basePTS: Double? = nil
    var nextSB = ro.copyNextSampleBuffer()
    let total = track.frames.count
    func checkFailed() throws {
        if writer.status == .failed { throw DemorecError("Export failed: \(writer.error?.localizedDescription ?? "writer error")") }
        if reader.status == .failed { throw DemorecError("Export failed: \(reader.error?.localizedDescription ?? "reader error")") }
    }

    func checkCancelled() throws {
        guard isCancelled?() == true else { return }
        reader.cancelReading(); writer.cancelWriting()
        try? FileManager.default.removeItem(at: outURL)
        throw ExportCancelled()
    }

    for i in 0..<total {
        try checkCancelled()
        let t = track.frames[i].sourceTime
        while let n = nextSB {
            let pts = CMSampleBufferGetPresentationTimeStamp(n).seconds
            if basePTS == nil { basePTS = pts }
            guard pts - basePTS! <= t else { break }
            if let ib = CMSampleBufferGetImageBuffer(n) { srcImg = CIImage(cvPixelBuffer: ib) }
            nextSB = ro.copyNextSampleBuffer()
        }
        guard let src = srcImg else { continue }
        let final = composer.compose(source: src, outputTime: Double(i) / fps)

        while !input.isReadyForMoreMediaData {
            try checkCancelled()
            try checkFailed()
            usleep(2000)
        }
        try checkFailed()
        var pb: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool else { throw DemorecError("Export failed: no pixel buffer pool") }
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { throw DemorecError("Export failed: couldn't allocate a frame") }
        ci.render(final, to: pb, bounds: canvas, colorSpace: srgb)
        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        if i % 30 == 0 { progress?(Double(i) / Double(max(total, 1))) }
    }

    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    if writer.status != .completed { throw DemorecError("Export failed: \(writer.error?.localizedDescription ?? "unknown error")") }
    progress?(1)
    return outURL
}
