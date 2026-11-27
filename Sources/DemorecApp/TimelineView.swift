import AppKit
import DemorecCore
import SwiftUI

/// Source-time clip timeline: the whole recording split into clips; removed clips are hatched.
struct TimelineView: View {
    @ObservedObject var model: EditorModel
    @State private var mode: Mode?
    @State private var startClip: Clip?
    enum Mode { case seek, done }
    private let h: CGFloat = 60, top: CGFloat = 24, gap: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let dur = max(model.sourceDuration, 0.001)
            let x = { (t: Double) in t / dur * w }
            let px = min(max(x(model.head), 0), w)
            let clips = model.clips
            let sel = model.selectedClip
            ZStack(alignment: .topLeading) {
                ruler(w: w, dur: dur, x: x)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(clips.enumerated()), id: \.offset) { _, c in
                        clipView(c, w: w, dur: dur, selected: c == sel)
                    }
                    ForEach(Array((model.session?.focus ?? []).enumerated()), id: \.offset) { _, f in
                        let a = x(f.a), b = x(f.b)
                        if b > a {
                            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.4))
                                .overlay(alignment: .leading) {
                                    if b - a >= 36 {
                                        Text(String(format: "%.1f×", f.z)).font(.system(size: 9, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.white).padding(.leading, 5)
                                    }
                                }
                                .frame(width: b - a, height: 16).offset(x: a, y: 4)
                                .allowsHitTesting(false)
                        }
                    }
                    ForEach(Array(visibleClicks(x).enumerated()), id: \.offset) { _, c in
                        let on = c.i == model.selected
                        let d: CGFloat = on ? 14 : 10
                        Circle().fill(on ? Color.accentColor : Color.white)
                            .overlay { Circle().strokeBorder(on ? Color.white : Color.black.opacity(0.7), lineWidth: on ? 2 : 1.5) }
                            .frame(width: d, height: d)
                            .offset(x: c.x - d / 2, y: h / 2 - d / 2)
                            .allowsHitTesting(false)
                    }
                    ForEach(Array(clips.dropFirst().enumerated()), id: \.offset) { _, c in
                        edge(c.a, x: x, w: w, dur: dur)
                    }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .offset(y: top)
                // playhead
                Rectangle().fill(Color.accentColor).frame(width: 2, height: h + 6).offset(x: px - 1, y: top - 2)
                    .allowsHitTesting(false)
                Text(clock(model.head))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                    .fixedSize()
                    .position(x: min(max(px, 20), w - 20), y: 8)
                    .allowsHitTesting(false)
            }
            .coordinateSpace(name: "tl")
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let t = max(0, min(g.location.x / w * dur, dur))
                    if mode == nil {
                        let t0 = max(0, min(g.startLocation.x / w * dur, dur))
                        if let c = visibleClicks(x).first(where: { abs($0.x - g.startLocation.x) < 7 }) {
                            mode = .done
                            model.selClip = nil
                            model.selected = c.i
                            model.seekSource(model.clicks[c.i].t)
                        } else {
                            mode = .seek
                            let hit = clips.first { $0.a <= t0 && t0 < $0.b } ?? clips.last
                            startClip = hit
                            model.selectClip(hit)
                        }
                    }
                    if mode == .seek {
                        if let c = startClip, c.removed, abs(g.translation.width) < 3 { model.seekSource(c.a) } else { model.seekSource(t) }
                    }
                }
                .onEnded { _ in mode = nil; startClip = nil })
        }
        .frame(height: h + top)
    }

    private func filmstrip(w: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(model.strip.enumerated()), id: \.offset) { _, img in
                Image(decorative: img, scale: 1).resizable().scaledToFill()
                    .frame(width: w / CGFloat(max(model.strip.count, 1)), height: h).clipped()
            }
        }
        .frame(width: w, height: h, alignment: .leading)
    }

    private func clipView(_ c: Clip, w: CGFloat, dur: Double, selected: Bool) -> some View {
        let a = c.a / dur * w, b = c.b / dur * w
        let l = c.a > 0 ? a + gap / 2 : a, r = c.b < dur ? b - gap / 2 : b
        let shape = RoundedRectangle(cornerRadius: 6)
        return ZStack(alignment: .topLeading) {
            Color.black
            filmstrip(w: w).offset(x: -l).opacity(c.removed ? 0.18 : 0.6)
            if c.removed { Hatch().foregroundStyle(Color.white.opacity(0.28)) }
        }
        .frame(width: max(r - l, 0), height: h, alignment: .topLeading)
        .clipShape(shape)
        .overlay { shape.strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.1), lineWidth: selected ? 2 : 1) }
        .offset(x: l)
    }

    /// 8 pt drag zone on the boundary between two clips.
    private func edge(_ t: Double, x: (Double) -> Double, w: CGFloat, dur: Double) -> some View {
        Rectangle().fill(Color.clear).frame(width: 8, height: h).contentShape(Rectangle())
            .offset(x: x(t) - 4)
            .onHover { $0 ? NSCursor.resizeLeftRight.set() : NSCursor.arrow.set() }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("tl"))
                .onChanged { g in model.trim(boundary: t, to: g.location.x / w * dur) }
                .onEnded { _ in model.endTrim() })
    }

    private func ruler(w: CGFloat, dur: Double, x: @escaping (Double) -> Double) -> some View {
        let step = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { x($0) >= 56 } ?? 600
        return Canvas { ctx, _ in
            for t in stride(from: 0, through: dur, by: step) {
                let px = x(t)
                ctx.fill(Path(CGRect(x: px, y: top - 6, width: 1, height: 5)), with: .color(.secondary))
                ctx.draw(Text(clock(t)).font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: px + 3, y: top - 10), anchor: .leading)
            }
        }
        .frame(width: w, height: top).allowsHitTesting(false)
    }

    private func visibleClicks(_ x: (Double) -> Double) -> [(i: Int, x: Double)] {
        model.clicks.enumerated().compactMap { i, c in model.isCut(c.t) ? nil : (i, x(c.t)) }
    }
}

/// Diagonal stripes in the foreground color.
struct Hatch: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var x = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 7
            }
            ctx.stroke(p, with: .foreground, lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}
