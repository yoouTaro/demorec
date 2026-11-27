import CoreImage
import Foundation

// CONTRACT shared by the CLI and DemorecApp. Keep these signatures; add more public API if needed.

/// One output frame's precomputed state (canvas coords, bottom-left origin).
public struct FrameState: Sendable {
    public var sourceTime: Double      // raw.mov time for this output frame (cuts applied)
    public var cursor: CGPoint         // smoothed cursor, canvas coords
    public var cursorVisible: Bool     // sample.inside
    public var dotAlpha: CGFloat       // click dot alpha, 0 = hidden
    public var zoom: CGFloat
    public var cam: CGPoint            // camera center, canvas coords
    public var sinceDown: Double = 99  // seconds since the last press started (click ring)
}

/// Everything time-based, computed once per edit (pure math, no video decoding).
public struct Track: Sendable {
    public var fps: Double
    public var size: CGSize            // output canvas, e.g. 1080x1920
    public var cuts: [[Double]]        // sanitized, sorted, source seconds
    public var outputDuration: Double  // seconds after cuts
    public var frames: [FrameState]    // one per output frame
    /// Output time -> source time.
    public func sourceTime(output t: Double) -> Double {
        var t = t
        for c in cuts where t >= c[0] { t += c[1] - c[0] }
        return t
    }
    /// Source time -> output time (times inside a cut map to the cut start).
    public func outputTime(source t: Double) -> Double {
        var o = t
        for c in cuts where t > c[0] { o -= min(t, c[1]) - c[0] }
        return o
    }
    /// Same track on a canvas `size` times bigger (positions scale, timing stays), for 2x export.
    public func scaled(to newSize: CGSize) -> Track {
        var t = self
        let k = newSize.width / size.width
        t.size = newSize
        for i in t.frames.indices {
            t.frames[i].cursor = CGPoint(x: t.frames[i].cursor.x * k, y: t.frames[i].cursor.y * k)
            t.frames[i].cam = CGPoint(x: t.frames[i].cam.x * k, y: t.frames[i].cam.y * k)
        }
        return t
    }
    public func frame(at outputTime: Double) -> FrameState {
        guard !frames.isEmpty else {
            return FrameState(sourceTime: 0, cursor: .zero, cursorVisible: false, dotAlpha: 0, zoom: 1, cam: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        return frames[min(max(Int(outputTime * fps + 1e-6), 0), frames.count - 1)]
    }
}

/// Short presses inside the window are clicks; drags and scrolls aren't.
func detectClicks(_ samples: [Sample]) -> [Click] {
    var clicks: [Click] = []
    var i = 1
    while i < samples.count {
        if samples[i].down && !samples[i - 1].down && samples[i].inside {
            var j = i
            while j < samples.count && samples[j].down { j += 1 }
            let e = samples[min(j, samples.count - 1)]
            if e.t - samples[i].t < 0.35 && hypot(e.x - samples[i].x, e.y - samples[i].y) < 30 {
                clicks.append(Click(t: samples[i].t, x: samples[i].x, y: samples[i].y))
            }
            i = j
        }
        i += 1
    }
    return clicks
}

/// Clicks of a session: `session.clicks` if present, else detected from samples (short press, small move).
public func sessionClicks(_ s: Session) -> [Click] { s.clicks ?? detectClicks(s.samples) }

/// Each click zooms in and back out; overlapping ones merge.
private func autoGroups(_ clicks: [Click]) -> [(a: Double, b: Double, first: Click)] {
    var segs: [(a: Double, b: Double, first: Click)] = []
    for c in clicks {
        if let l = segs.last, c.t - 0.9 < l.b { segs[segs.count - 1].b = c.t + 1.4 } else { segs.append((c.t - 0.9, c.t + 1.4, c)) }
    }
    return segs
}

/// The zooms the renderer would make from `autoZoom` (one Focus per merged click group).
/// The editor calls this once to turn auto zoom into an explicit, editable `focus` list.
public func autoFocus(_ s: Session) -> [Focus] {
    guard let z = s.autoZoom else { return [] }
    // One zoom per click. Close clicks share the zoom: it pans between them, split halfway, so each click owns its own range.
    var out: [Focus] = []
    for c in sessionClicks(s) {
        var a = c.t - 0.9
        if let l = out.last, a < l.b {
            a = max(a, (l.b - 1.4 + c.t) / 2)
            out[out.count - 1].b = a
        }
        out.append(Focus(a: a, b: c.t + 1.4, x: c.x, y: c.y, z: z))
    }
    return out
}

/// Source pixels (top-left origin) -> canvas (bottom-left origin), with the cropped screen fitted inside the canvas minus `padding` per side.
struct Layout {
    let W: CGFloat, H: CGFloat, crop: Rect, s: CGFloat, ox: CGFloat, oy: CGFloat, cw: CGFloat, ch: CGFloat
    init(crop: Rect?, sourceSize: CGSize, size: CGSize, padding: Double) {
        W = size.width; H = size.height
        let c = crop ?? Rect(x: 0, y: 0, w: Double(sourceSize.width), h: Double(sourceSize.height))
        self.crop = c; cw = CGFloat(c.w); ch = CGFloat(c.h)
        let f = CGFloat(1 - 2 * padding)
        s = min(W * f / cw, H * f / ch)
        ox = (W - cw * s) / 2; oy = (H - ch * s) / 2
    }
    var phoneRect: CGRect { CGRect(x: ox, y: oy, width: cw * s, height: ch * s) }
    func toCanvas(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: ox + CGFloat((x - crop.x) / crop.w) * cw * s, y: oy + (1 - CGFloat((y - crop.y) / crop.h)) * ch * s)
    }
}

/// Space around the window per side; none when there is no background.
func layoutPadding(_ ses: Session) -> Double {
    let st = ses.style ?? Style()
    return st.background == "none" ? 0 : st.padding
}

/// Output canvas at 1x (what the preview uses): 1080x1920 for tall windows, 1920x1080 for wide ones;
/// background "none" uses the crop's own shape with a 1080 short side. `scale` multiplies it (export).
public func canvasSize(session: Session, sourceSize: CGSize, scale: Double = 1) -> CGSize {
    let w = session.crop?.w ?? Double(sourceSize.width), h = session.crop?.h ?? Double(sourceSize.height)
    var cw = 1080.0, ch = 1920.0
    if session.style?.background == "none" {
        if w > h { ch = 1080; cw = (1080 * w / h / 2).rounded() * 2 } else { cw = 1080; ch = (1080 * h / w / 2).rounded() * 2 }
    } else if w > h { cw = 1920; ch = 1080 }
    return CGSize(width: (cw * scale / 2).rounded() * 2, height: (ch * scale / 2).rounded() * 2)
}

/// Deterministic zoom matching the bars: full level `ramp` after a, back to 1 by b.
/// Segments that touch (next.a <= prev.b + 0.05) form a chain that holds zoom and only blends levels across each joint.
private struct ZoomPlan {
    static let ramp = 0.6
    let segs: [(a: Double, b: Double, z: Double)]
    var chains: [ClosedRange<Int>] = []
    init(_ input: [(a: Double, b: Double, z: Double)]) {
        segs = input.sorted { $0.a < $1.a }
        var lo = 0
        for i in segs.indices where i > 0 && segs[i].a > segs[i - 1].b + 0.05 { chains.append(lo...(i - 1)); lo = i }
        if !segs.isEmpty { chains.append(lo...(segs.count - 1)) }
    }
    /// Zoom level at source time t and the segment owning the camera target (nil outside every zoom).
    func at(_ t: Double) -> (zoom: Double, seg: Int?) {
        for ch in chains where t >= segs[ch.lowerBound].a && t <= segs[ch.upperBound].b {
            var level = segs[ch.lowerBound].z, idx = ch.lowerBound
            for i in ch.dropFirst() {
                let j = (segs[i].a + segs[i - 1].b) / 2
                level += (segs[i].z - level) * ease(min(max((t - (j - 0.3)) / 0.6, 0), 1))
                if t >= j { idx = i }
            }
            let f = segs[ch.lowerBound], l = segs[ch.upperBound]
            let rin = max(min(Self.ramp, (f.b - f.a) / 2), 1e-6), rout = max(min(Self.ramp, (l.b - l.a) / 2), 1e-6)
            let env = min(ease(min(max((t - f.a) / rin, 0), 1)), ease(min(max((l.b - t) / rout, 0), 1)))
            return (1 + (level - 1) * env, idx)
        }
        return (1, nil)
    }
}

public func buildTrack(session ses: Session, sourceDuration duration: Double, sourceSize: CGSize,
                       size: CGSize? = nil, fps: Double = 60) -> Track {
    let size = size ?? canvasSize(session: ses, sourceSize: sourceSize)
    let W = size.width, H = size.height
    let lay = Layout(crop: ses.crop, sourceSize: sourceSize, size: size, padding: layoutPadding(ses))
    let samples = ses.samples
    let clicks = sessionClicks(ses)
    let segs = ses.focus == nil && ses.autoZoom != nil ? autoGroups(clicks) : []
    var cuts: [[Double]] = []
    let clamped = (ses.cuts ?? []).filter { $0.count == 2 }.map { [min(max($0[0], 0), duration), min(max($0[1], 0), duration)] }
    for c in clamped.filter({ $0[1] > $0[0] }).sorted(by: { $0[0] < $1[0] }) {
        if let l = cuts.last, c[0] <= l[1] { cuts[cuts.count - 1][1] = max(l[1], c[1]) } else { cuts.append(c) }
    }
    let kept = duration - cuts.reduce(0) { $0 + $1[1] - $1[0] }
    let total = max(0, Int(kept * fps))
    var track = Track(fps: fps, size: size, cuts: cuts, outputDuration: kept, frames: [])
    track.frames.reserveCapacity(total)

    var si = 0
    var z: CGFloat = 1, camX = W / 2, camY = H / 2, vx: CGFloat = 0, vy: CGFloat = 0
    var cur: CGPoint? = nil
    var lastDown: Double = -10, pressStart: Double = -10, wasDown = false
    let dt = CGFloat(1 / fps)
    let focus = (ses.focus ?? []).sorted { $0.a < $1.a }
    let plan = ZoomPlan(ses.focus != nil ? focus.map { ($0.a, $0.b, $0.z) } : segs.map { ($0.a, $0.b, ses.autoZoom ?? 1.45) })

    for i in 0..<total {
        let t = track.sourceTime(output: Double(i) / fps)

        // Cursor at t, interpolated, lightly smoothed.
        while si + 1 < samples.count && samples[si + 1].t <= t { si += 1 }
        var m = samples.isEmpty ? Sample(t: t, x: 0, y: 0, down: false, inside: false) : samples[si]
        if si + 1 < samples.count, samples[si].t <= t {
            let a = samples[si], b = samples[si + 1], f = (t - a.t) / max(b.t - a.t, 1e-6)
            m.x = a.x + (b.x - a.x) * f; m.y = a.y + (b.y - a.y) * f
        }
        let target = lay.toCanvas(m.x, m.y)
        var c = cur ?? target
        let ka = 1 - exp(-dt * 28)
        c.x += (target.x - c.x) * ka; c.y += (target.y - c.y) * ka
        cur = c
        if m.down { lastDown = t; if !wasDown { pressStart = t } }
        wasDown = m.down
        var dotAlpha: CGFloat = 0
        if m.inside {
            let since = t - lastDown
            if m.down || since < 0.3 { dotAlpha = m.down ? 1 : CGFloat(1 - since / 0.3) }
        }

        // Zoom follows the bars exactly; position springs between points and starts at the target when zoom is ~1.
        let (zl, seg) = plan.at(t)
        z = CGFloat(zl)
        var tx = W / 2, ty = H / 2
        if let seg {
            if ses.focus != nil { let p = lay.toCanvas(focus[seg].x, focus[seg].y); tx = p.x; ty = p.y }
            else {
                let k = clicks.first(where: { $0.t > t && $0.t - t < 0.9 }) ?? clicks.last(where: { $0.t <= t }) ?? clicks[0]
                let p = lay.toCanvas(k.x, k.y); tx = p.x; ty = p.y
            }
        }
        if z < 1.02 {
            camX = tx; camY = ty; vx = 0; vy = 0
        } else {
            let kP: CGFloat = 16
            vx += (kP * (tx - camX) - 2 * sqrt(kP) * vx) * dt; camX += vx * dt
            vy += (kP * (ty - camY) - 2 * sqrt(kP) * vy) * dt; camY += vy * dt
        }
        let hw = W / (2 * z), hh = H / (2 * z)
        camX = min(max(camX, hw), W - hw); camY = min(max(camY, hh), H - hh)

        track.frames.append(FrameState(sourceTime: t, cursor: c, cursorVisible: m.inside, dotAlpha: dotAlpha,
                                       zoom: z, cam: CGPoint(x: camX, y: camY), sinceDown: t - pressStart))
    }
    return track
}
