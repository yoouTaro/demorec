import AppKit
import Foundation
import ScreenCaptureKit

/// One mouse-driven take of one window: ScreenCaptureKit video (no system cursor) + a 120 Hz mouse log.
/// stop() writes raw.mov + session.json (clicks, crop for Simulator, autoZoom) into `dir` and does NOT render.
@MainActor public final class Recorder {
    private final class Log: @unchecked Sendable { var raw: [(t: Double, x: Double, y: Double, down: Bool, inside: Bool)] = []; var frame: CGRect = .zero }

    /// Session folder, e.g. ~/Movies/demorec/<name>-<time>. Valid after start().
    public private(set) var dir: URL = URL(fileURLWithPath: "/")
    /// Name of the recorded app, e.g. "Simulator". Valid after start().
    public private(set) var appName = ""
    /// Clicks found by stop().
    public private(set) var clicks: [Click] = []
    /// Capture size in pixels.
    public var pixelSize: CGSize { CGSize(width: cap.pixelWidth, height: cap.pixelHeight) }

    private let window: SCWindow
    private let zoom: Bool
    private let cap: WindowCapture
    private let log = Log()
    private var timer: Timer?
    private var recording = false

    public convenience init(window: SCWindow, zoom: Bool = true) { self.init(window: window, filter: nil, zoom: zoom) }

    private init(window: SCWindow, filter: SCContentFilter?, zoom: Bool) {
        self.window = window
        self.zoom = zoom
        cap = WindowCapture(window: window, filter: filter)
        appName = cap.appName
    }

    /// `filter` from SCContentSharingPicker; must contain one window (filter.includedWindows.first).
    public convenience init(filter: SCContentFilter, zoom: Bool = true) throws {
        guard let w = filter.includedWindows.first else { throw DemorecError("The picked item has no window. Pick a window, not a display or an app.") }
        self.init(window: w, filter: filter, zoom: zoom)
    }

    public func start() async throws {
        guard !recording else { return }
        let slug = String(appName.lowercased().filter { $0.isLetter || $0.isNumber })
        dir = sessionDir(slug.isEmpty ? "record" : slug)
        try await cap.start(to: dir.appendingPathComponent("raw.mov"))
        let deadline = Date().addingTimeInterval(5)
        while !cap.started {
            if let e = cap.streamError { throw DemorecError("Capture stopped: \(e.localizedDescription)") }
            if Date() > deadline { _ = try? await cap.stop(); throw DemorecError("No frames from \"\(appName)\" after 5 seconds. Is the window visible?") }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        recording = true

        let log = log
        log.frame = window.frame
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let wid = window.windowID, scale = Double(cap.scale)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
            if let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
               let b = list.first?[kCGWindowBounds as String] as? NSDictionary, let f = CGRect(dictionaryRepresentation: b) { log.frame = f }
            let p = NSEvent.mouseLocation
            let x = p.x - log.frame.minX, y = (primaryH - p.y) - log.frame.minY
            let inside = x >= 0 && y >= 0 && x <= log.frame.width && y <= log.frame.height
            log.raw.append((hostNow(), x * scale, y * scale, NSEvent.pressedMouseButtons & 1 == 1 && inside, inside))
        }
    }

    @discardableResult public func stop() async throws -> URL {
        guard recording else { throw DemorecError("Not recording.") }
        recording = false
        timer?.invalidate()
        timer = nil
        let raw = log.raw
        let (first, _) = try await cap.stop()
        let samples = raw.map { Sample(t: $0.t - first, x: $0.x, y: $0.y, down: $0.down, inside: $0.inside) }.filter { $0.t >= -0.5 }
        clicks = detectClicks(samples)
        var crop: Rect? = nil
        if appName.lowercased().contains("simulator"),
           let r = detectScreen(in: dir.appendingPathComponent("raw.mov"), aspect: 402.0 / 874.0) {
            crop = Rect(x: r.x + 4, y: r.y + 4, w: r.w - 8, h: r.h - 8)
        }
        saveSession(Session(crop: crop, radius: crop == nil ? nil : 0.16, samples: samples, clicks: clicks,
                            focus: nil, autoZoom: zoom ? 1.45 : nil, cuts: nil), in: dir)
        return dir
    }
}
