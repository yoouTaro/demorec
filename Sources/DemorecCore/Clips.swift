import Foundation

/// A stretch of the source recording between two boundaries (split points or cut edges).
public struct Clip: Equatable, Sendable {
    public var a: Double, b: Double
    public var removed: Bool
    public init(a: Double, b: Double, removed: Bool) { self.a = a; self.b = b; self.removed = removed }
}

/// Pure timeline edits. `cuts` are the removed ranges, `splits` extra boundaries, all in source seconds.
public enum Clips {
    public static let minClip = 0.1        // shortest clip a trim may leave
    public static let minSplitGap = 0.05   // a split closer than this to a boundary is ignored
    static let eps = 1e-6

    /// Clamped, sorted cuts with touching ranges joined.
    public static func mergeCuts(_ cuts: [[Double]], duration: Double) -> [[Double]] {
        var r: [[Double]] = []
        let c = cuts.filter { $0.count == 2 }.map { [min(max($0[0], 0), duration), min(max($0[1], 0), duration)] }
        for x in c.filter({ $0[1] - $0[0] > eps }).sorted(by: { $0[0] < $1[0] }) {
            if let l = r.last, x[0] <= l[1] + eps { r[r.count - 1][1] = max(l[1], x[1]) } else { r.append(x) }
        }
        return r
    }

    static func unique(_ v: [Double]) -> [Double] {
        var r: [Double] = []
        for x in v.sorted() where r.last.map({ x - $0 > eps }) ?? true { r.append(x) }
        return r
    }

    /// Segments of [0, duration] between split points and cut edges. Removed when inside a cut.
    public static func clips(duration: Double, splits: [Double], cuts: [[Double]]) -> [Clip] {
        guard duration > 0 else { return [] }
        let cuts = mergeCuts(cuts, duration: duration)
        let pts = unique([0, duration] + splits.filter { $0 > 0 && $0 < duration } + cuts.flatMap { $0 })
        return zip(pts, pts.dropFirst()).map { a, b in
            let m = (a + b) / 2
            return Clip(a: a, b: b, removed: cuts.contains { $0[0] <= m && m < $0[1] })
        }
    }

    /// Splits with `t` added, or nil when `t` is within 0.05 s of an existing boundary.
    public static func adding(split t: Double, duration: Double, splits: [Double], cuts: [[Double]]) -> [Double]? {
        let cs = clips(duration: duration, splits: splits, cuts: cuts)
        guard let last = cs.last, cs.allSatisfy({ abs($0.a - t) >= minSplitGap }), abs(last.b - t) >= minSplitGap else { return nil }
        return unique(splits + [t])
    }

    /// Removes the clip if it is kept, restores it if removed. Its edges stay as splits so each clip restores on its own.
    public static func toggled(_ c: Clip, duration: Double, splits: [Double], cuts: [[Double]]) -> (splits: [Double], cuts: [[Double]]) {
        let sp = unique(splits + [c.a, c.b].filter { $0 > 0 && $0 < duration })
        let cs = mergeCuts(cuts, duration: duration)
        guard c.removed else { return (sp, mergeCuts(cs + [[c.a, c.b]], duration: duration)) }
        var out: [[Double]] = []
        for x in cs {
            if x[1] <= c.a + eps || x[0] >= c.b - eps { out.append(x); continue }
            if x[0] < c.a - eps { out.append([x[0], c.a]) }
            if x[1] > c.b + eps { out.append([c.b, x[1]]) }
        }
        return (sp, out)
    }

    /// Moves the boundary at `old` (a split and/or a cut edge) to `new`, keeping both neighbours at least 0.1 s long.
    public static func trimmed(boundary old: Double, to new: Double, duration: Double, splits: [Double], cuts: [[Double]]) -> (splits: [Double], cuts: [[Double]]) {
        let cs = clips(duration: duration, splits: splits, cuts: cuts)
        guard let i = cs.indices.dropFirst().first(where: { abs(cs[$0].a - old) < eps }) else { return (splits, cuts) }
        let lo = cs[i - 1].a + minClip, hi = cs[i].b - minClip
        guard lo <= hi else { return (splits, cuts) }
        let t = min(max(new, lo), hi)
        func mv(_ x: Double) -> Double { abs(x - old) < eps ? t : x }
        return (unique(splits.map(mv)), mergeCuts(cuts.map { $0.map(mv) }, duration: duration))
    }
}
