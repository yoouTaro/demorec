import AVFoundation
import AppKit
import CoreImage
import DemorecCore

@MainActor
final class EditorModel: ObservableObject {
    let dir: URL
    let player = AVPlayer()
    @Published var session: Session?
    @Published var clicks: [Click] = []
    @Published var track: Track?
    @Published var time = 0.0            // output time
    @Published var selected: Int?        // index into clicks
    @Published var selClip: Double?      // a source time inside the selected clip
    @Published var parked: Double?       // playhead source time while it sits inside a removed clip
    @Published var progress: Double?     // non-nil while exporting
    @Published var cutting = false       // auto cut idle is running
    @Published var toast: String?        // short message over the preview
    @Published var canUndoCut = false
    struct Snap: Equatable { var cuts: [[Double]]; var splits: [Double] }
    private var snapBeforeAuto: Snap?
    private var undoStack: [Snap] = []
    private var redoStack: [Snap] = []
    private var trimBase: Snap?
    private var trimOld = 0.0
    private var toastToken = UUID()
    @Published var exportState: ExportState?  // non-nil while the export sheet is open
    @Published var strip: [CGImage] = []  // filmstrip frames across the whole recording
    @Published var dragSpot: CGPoint?    // ring position (0...1, top-left origin) while dragging
    private var debounce: Task<Void, Never>?
    private var stripTask: Task<Void, Never>?
    private var exportFlag: CancelFlag?
    private var composer: Composer?
    private var asset: AVURLAsset?
    private var videoTrack: AVAssetTrack?
    private var duration = 0.0
    private var size = CGSize.zero
    @Published var canvas = CGSize(width: 540, height: 960)
    @Published var playing = false

    init(dir: URL) {
        self.dir = dir
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let p = self.player.rate != 0
                if p { self.time = t.seconds; self.parked = nil }
                if p != self.playing { self.playing = p }
            }
        }
    }

    func load() async {
        do {
            var s = try loadSession(in: dir)
            if s.focus == nil { s.focus = autoFocus(s); s.autoZoom = nil }
            let a = AVURLAsset(url: dir.appendingPathComponent("raw.mov"))
            duration = try await a.load(.duration).seconds
            videoTrack = try await a.loadTracks(withMediaType: .video).first
            size = try await videoTrack?.load(.naturalSize) ?? .zero
            asset = a
            clicks = sessionClicks(s)
            session = s
            saveSession(s, in: dir)
            rebuild()
            loadStrip()
        } catch { print("load failed: \(error)") }
    }

    // MARK: edits

    func edit(_ f: (inout Session) -> Void) {
        guard var s = session else { return }
        f(&s)
        session = s
        saveSession(s, in: dir)
        rebuild()
    }

    func rebuild() {
        guard let s = session, let src = videoTrack else { return }
        let srcTime = head
        let full = canvasSize(session: s, sourceSize: size)
        canvas = full
        let tr = buildTrack(session: s, sourceDuration: duration, sourceSize: size, size: canvas)
        track = tr
        guard !tr.frames.isEmpty else {   // everything removed: nothing to show
            composer = nil
            player.replaceCurrentItem(with: nil)
            time = 0
            return
        }
        let composer = Composer(session: s, track: tr, sourceSize: size)
        self.composer = composer

        let comp = AVMutableComposition()
        let vt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let scale: CMTimeScale = 60000
        var out = CMTime.zero
        var cursor = 0.0
        for (a, b) in tr.cuts.map({ ($0[0], $0[1]) }) + [(duration, duration)] {
            if a > cursor {
                let r = CMTimeRange(start: CMTime(seconds: cursor, preferredTimescale: scale),
                                    end: CMTime(seconds: a, preferredTimescale: scale))
                try? vt?.insertTimeRange(r, of: src, at: out)
                out = out + r.duration
            }
            cursor = b
        }
        let vc = AVMutableVideoComposition(asset: comp) { request in
            let img = composer.compose(source: request.sourceImage, outputTime: request.compositionTime.seconds)
            request.finish(with: img, context: nil)
        }
        vc.renderSize = canvas
        vc.frameDuration = CMTime(value: 1, timescale: 60)
        let item = AVPlayerItem(asset: comp)
        item.videoComposition = vc
        player.replaceCurrentItem(with: item)
        seekSource(srcTime)
    }

    private func loadStrip() {
        let url = dir.appendingPathComponent("raw.mov")
        let times = (0..<12).map { (Double($0) + 0.5) / 12 * duration }
        stripTask?.cancel()
        stripTask = Task {
            let imgs = await frames(of: url, at: times, height: 128)
            if !Task.isCancelled { strip = imgs }
        }
    }

    /// Source time of the playhead.
    var head: Double { parked ?? track?.sourceTime(output: time) ?? 0 }
    var sourceDuration: Double { duration }

    /// Seeks to a source time. Inside a removed clip the playhead is parked there and the preview shows the cut point.
    func seekSource(_ s: Double) {
        let s = max(0, min(s, duration))
        seek(track?.outputTime(source: s) ?? 0)
        parked = isCut(s) ? s : nil
    }

    func seek(_ t: Double) {
        let t = max(0, min(t, track?.outputDuration ?? 0))
        time = t
        parked = nil
        player.seek(to: CMTime(seconds: t, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        player.rate == 0 ? player.play() : player.pause()
        playing = player.rate != 0
    }

    // MARK: cuts

    var clips: [Clip] { Clips.clips(duration: duration, splits: session?.splits ?? [], cuts: session?.cuts ?? []) }
    var selectedClip: Clip? { selClip.flatMap { m in clips.first { $0.a <= m && m < $0.b } } }

    func selectClip(_ c: Clip?) {
        selClip = c.map { ($0.a + $0.b) / 2 }
        if c != nil { selected = nil }
    }

    private var snap: Snap { Snap(cuts: session?.cuts ?? [], splits: session?.splits ?? []) }

    private func apply(_ s: Snap) { edit { $0.cuts = s.cuts; $0.splits = s.splits } }

    private func push() { undoStack.append(snap); redoStack.removeAll() }

    func undo() {
        guard let p = undoStack.popLast() else { return }
        redoStack.append(snap)
        apply(p)
    }

    func redo() {
        guard let n = redoStack.popLast() else { return }
        undoStack.append(snap)
        apply(n)
    }

    func split() {
        guard let sp = Clips.adding(split: head, duration: duration, splits: session?.splits ?? [], cuts: session?.cuts ?? []) else { return }
        push()
        edit { $0.splits = sp }
    }

    /// Delete on a selected clip: remove it, or restore it when it is already removed.
    func toggleSelectedRemoved() {
        guard let c = selectedClip else { return }
        let r = Clips.toggled(c, duration: duration, splits: session?.splits ?? [], cuts: session?.cuts ?? [])
        push()
        edit { $0.splits = r.splits; $0.cuts = r.cuts }
    }

    /// Trim: updates in memory while dragging; `endTrim()` saves.
    func trim(boundary old: Double, to t: Double) {
        if trimBase == nil { trimBase = snap; trimOld = old }
        guard let b = trimBase else { return }
        let r = Clips.trimmed(boundary: trimOld, to: t, duration: duration, splits: b.splits, cuts: b.cuts)
        session?.splits = r.splits
        session?.cuts = r.cuts
    }

    func endTrim() {
        guard let b = trimBase else { return }
        trimBase = nil
        guard snap != b else { return }
        undoStack.append(b)
        redoStack.removeAll()
        commit()
    }

    func autoCutIdle() {
        guard let s = session, !cutting else { return }
        cutting = true
        let dir = dir
        Task.detached {
            let idle = idleCuts(dir: dir, session: s)
            await MainActor.run {
                self.cutting = false
                let d = self.duration
                let old = Clips.mergeCuts(self.session?.cuts ?? [], duration: d), new = Clips.mergeCuts(old + idle, duration: d)
                func total(_ c: [[Double]]) -> Double { c.reduce(0) { $0 + $1[1] - $1[0] } }
                let saved = total(new) - total(old)
                guard saved > 0.05 else { self.show("No idle moments found"); return }
                let before = self.snap
                var splits = self.session?.splits ?? []
                for t in idle.flatMap({ $0 }) {
                    if let sp = Clips.adding(split: t, duration: d, splits: splits, cuts: new) { splits = sp }
                }
                self.snapBeforeAuto = before
                self.push()
                self.edit { $0.cuts = new; $0.splits = splits }
                self.show(String(format: "Cut %d idle moment%@ · %.1fs shorter", idle.count, idle.count == 1 ? "" : "s", saved), undo: true)
            }
        }
    }

    func undoAutoCut() {
        guard let old = snapBeforeAuto else { return }
        snapBeforeAuto = nil
        if undoStack.last == old { undo() } else { push(); apply(old) }
        show("Cuts undone")
    }

    func show(_ text: String, undo: Bool = false) {
        let token = UUID()
        toastToken = token
        toast = text
        canUndoCut = undo
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if self.toastToken == token { self.toast = nil; self.canUndoCut = false }
        }
    }

    func isCut(_ t: Double) -> Bool { clips.contains { $0.removed && $0.a <= t && t < $0.b } }

    // MARK: zoom

    func focusIndex(_ c: Click) -> Int? { session?.focus?.firstIndex { $0.a <= c.t && c.t <= $0.b } }

    func setZoom(_ on: Bool, click c: Click) {
        let i = focusIndex(c)
        edit {
            if on, i == nil {
                $0.focus = ($0.focus ?? []) + [Focus(a: c.t - 0.9, b: c.t + 2, x: c.x, y: c.y, z: 1.6)]
            } else if !on, let i { $0.focus?.remove(at: i) }
        }
    }

    /// Updates the value in memory only; call `commit()` when the drag ends.
    func updateFocus(click c: Click, level: Double? = nil, hold: Double? = nil) {
        guard let i = focusIndex(c) else { return }
        if let level { session?.focus?[i].z = level }
        if let hold { session?.focus?[i].b = c.t + hold }
    }

    // MARK: style

    var style: Style { session?.style ?? Style() }
    var totalTime: Double { track?.outputDuration ?? 0 }

    /// Applies the change in memory only; call `commit()` when the drag ends.
    func updateStyle(_ f: (inout Style) -> Void) {
        guard session != nil else { return }
        var st = session?.style ?? Style()
        f(&st)
        session?.style = st
    }

    func setStyle(_ f: (inout Style) -> Void) {
        updateStyle(f)
        commit()
    }

    /// For controls that fire continuously (ColorPicker): update now, save + rebuild after a pause.
    func setStyleDebounced(_ f: (inout Style) -> Void) {
        updateStyle(f)
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { commit() }
        }
    }

    func commit() {
        guard let s = session else { return }
        saveSession(s, in: dir)
        rebuild()
    }

    /// The selected click's zoom focus.
    private var selectedFocus: (click: Click, index: Int)? {
        guard let c = selected.flatMap({ $0 < clicks.count ? clicks[$0] : nil }), let i = focusIndex(c) else { return nil }
        return (c, i)
    }

    /// Focus point of the selected click's zoom as shown at the current frame (0...1, top-left origin).
    var spot: CGPoint? {
        if let dragSpot { return dragSpot }
        guard let (_, i) = selectedFocus, let f = session?.focus?[i], let composer else { return nil }
        let p = composer.canvasPoint(source: CGPoint(x: f.x, y: f.y), outputTime: time)
        return CGPoint(x: p.x / canvas.width, y: 1 - p.y / canvas.height)
    }

    /// Moves the focus point in memory; `endSpotDrag()` saves.
    func dragSpot(to p: CGPoint) {
        guard let (_, i) = selectedFocus, let composer else { return }
        let q = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        dragSpot = q
        let sp = composer.sourcePoint(canvas: CGPoint(x: q.x * canvas.width, y: (1 - q.y) * canvas.height), outputTime: time)
        session?.focus?[i].x = sp.x; session?.focus?[i].y = sp.y
    }

    func endSpotDrag() {
        guard dragSpot != nil else { return }
        dragSpot = nil
        commit()
    }

    /// True when the selected zoom's spot is not the click's own point.
    var spotMoved: Bool {
        guard let (c, i) = selectedFocus, let f = session?.focus?[i] else { return false }
        return abs(f.x - c.x) > 0.5 || abs(f.y - c.y) > 0.5
    }

    func resetSpot() {
        guard let (c, i) = selectedFocus else { return }
        edit { $0.focus?[i].x = c.x; $0.focus?[i].y = c.y }
    }

    // MARK: export

    func export() {
        guard exportState == nil, totalTime > 0 else { return }
        exportState = .running
        progress = 0
        let dir = dir
        let flag = CancelFlag()
        exportFlag = flag
        Task.detached {
            do {
                let url = try exportFinal(dir: dir, progress: { p in
                    Task { @MainActor in if self.exportFlag === flag, self.progress != nil { self.progress = p } }
                }, isCancelled: { flag.value })
                let done = await ExportDone.make(url)
                await MainActor.run {
                    self.progress = nil
                    self.exportFlag = nil
                    self.exportState = .done(done)
                }
            } catch {
                await MainActor.run {
                    self.progress = nil
                    self.exportFlag = nil
                    self.exportState = nil
                    if error is ExportCancelled { return }
                    let a = NSAlert()
                    a.messageText = "Export failed"
                    a.informativeText = error.localizedDescription
                    a.runModal()
                }
            }
        }
    }

    /// Cancel while rendering, dismiss once done.
    func closeExport() {
        if case .running = exportState { exportFlag?.value = true } else { exportState = nil }
    }
}

enum ExportState { case running, done(ExportDone) }

struct ExportDone {
    let url: URL
    let thumb: CGImage?
    let megabytes: Double
    let duration: Double

    static func make(_ url: URL) async -> ExportDone {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let dur = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        let thumb = await frames(of: url, at: [0], height: 360).first
        return ExportDone(url: url, thumb: thumb, megabytes: Double(bytes) / 1_048_576, duration: dur)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
