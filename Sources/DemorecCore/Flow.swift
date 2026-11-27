import AVFoundation
import Foundation

/// A scripted take: demorec drives the device with `driver` (agent-device) while recording the window.
struct Flow: Codable {
    var name: String?
    var window: String?        // window to record, default "Simulator"
    var driver: String?        // agent-device command; --driver or DEMOREC_DRIVER override it
    var screen: [Double]?      // device size in points; read from the driver when missing
    var maxIdle: Double?       // longest still moment kept, in seconds (default 0.8)
    var steps: [Step]
}

struct Scroll: Codable { var px: Double; var at: [Double]?; var ms: Double? }

struct Step: Codable {
    var tap: [Double]?         // [x, y] in device points
    var swipe: [Double]?       // [x1, y1, x2, y2]
    var scroll: Scroll?        // px > 0 scrolls down
    var wait: Double?          // seconds
    var cmd: [String]?         // any other driver command, no cursor
    var hold: Double?          // seconds kept on screen after this step (default 0.6)
    var focus: Double?         // start zooming to this level on this step's point
    var focusAt: [Double]?     // zoom on this point instead
    var unfocus: Bool?         // zoom back out after this step
}

struct Driver {
    let command: String

    @discardableResult
    func run(_ args: [String]) -> String {
        let p = Process()
        if command.contains("/") {
            p.executableURL = URL(fileURLWithPath: command)
            p.arguments = args
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = [command] + args
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { fail("Could not run driver \(command): \(error.localizedDescription)") }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }

    /// Device size in points, from the driver's screenshot output "(402x874 @1x)".
    func screenSize() -> (Double, Double)? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("demorec-size.png").path
        let out = run(["screenshot", tmp])
        guard let r = try? NSRegularExpression(pattern: "\\((\\d+)x(\\d+) @"),
              let m = r.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)),
              let w = Double(out[Range(m.range(at: 1), in: out)!]), let h = Double(out[Range(m.range(at: 2), in: out)!]) else { return nil }
        return (w, h)
    }
}

private struct Done { var step: Step; var b: Double; var e: Double }
/// A cursor event in device points: a tap at t, or a drag from t to t1.
private struct Event { var t: Double; var t1: Double; var x: Double; var y: Double; var x1: Double; var y1: Double; var drag: Bool; var step: Step }

public func runFlow(path: String, driverOverride: String?, noEdit: Bool = false) async {
    guard let data = FileManager.default.contents(atPath: path) else { fail("Can't read \(path)") }
    let flow: Flow
    do { flow = try JSONDecoder().decode(Flow.self, from: data) } catch { fail("Bad flow file: \(error)") }
    for (i, s) in flow.steps.enumerated() {
        let n = i + 1
        if let v = s.tap, v.count != 2 { fail("Step \(n): tap needs [x, y], got \(v.count) values") }
        if let v = s.swipe, v.count != 4 { fail("Step \(n): swipe needs [x1, y1, x2, y2], got \(v.count) values") }
        if let v = s.scroll?.at, v.count != 2 { fail("Step \(n): scroll.at needs [x, y], got \(v.count) values") }
        if let v = s.focusAt, v.count != 2 { fail("Step \(n): focusAt needs [x, y], got \(v.count) values") }
    }
    let driver = Driver(command: driverOverride ?? ProcessInfo.processInfo.environment["DEMOREC_DRIVER"] ?? flow.driver ?? "agent-device")
    guard let (sw, sh) = flow.screen.flatMap({ $0.count == 2 ? ($0[0], $0[1]) : nil }) ?? driver.screenSize() else {
        fail("Couldn't read the device size from the driver. Add \"screen\": [402, 874] to the flow.")
    }

    let win = await WindowCapture.find(flow.window ?? "Simulator")
    let dir = sessionDir(flow.name ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
    let cap = WindowCapture(window: win)
    do { try await cap.start(to: dir.appendingPathComponent("raw.mov")) } catch { fail("\(error.localizedDescription)") }
    while !cap.started { try? await Task.sleep(nanoseconds: 50_000_000) }
    let t0 = hostNow()
    print("Recording \(cap.appName) (\(cap.pixelWidth)x\(cap.pixelHeight)), \(flow.steps.count) steps")

    try? await Task.sleep(nanoseconds: 1_200_000_000)
    var done: [Done] = []
    for (n, st) in flow.steps.enumerated() {
        let b = hostNow()
        if let p = st.tap { driver.run(["press", fmt(p[0]), fmt(p[1])]) }
        else if let p = st.swipe { driver.run(["swipe"] + p.map(fmt)) }
        else if let sc = st.scroll {
            driver.run(["scroll", sc.px > 0 ? "down" : "up", "--pixels", fmt(abs(sc.px)), "--duration-ms", fmt(sc.ms ?? 900)])
        } else if let c = st.cmd { driver.run(c) }
        else if let w = st.wait { try? await Task.sleep(nanoseconds: UInt64(w * 1e9)) }
        let e = hostNow()
        done.append(Done(step: st, b: b, e: e))
        print("  step \(n + 1)/\(flow.steps.count) \(String(format: "%.1f", e - b))s")
        if st.wait == nil {
            try? await Task.sleep(nanoseconds: UInt64((max(st.hold ?? 0.6, 1.0) + 0.4) * 1e9))
        }
    }
    let first: Double
    do { first = try await cap.stop().first } catch { fail("\(error.localizedDescription)") }
    _ = t0

    // Screen rect inside the window (Simulator bezel), in pixels.
    let isSim = cap.appName.lowercased().contains("simulator")
    let screenRect = isSim ? detectScreen(in: dir.appendingPathComponent("raw.mov"), aspect: sw / sh) : nil
    if isSim && screenRect == nil { print("Couldn't find the screen inside the Simulator window, using the whole window.") }
    let full = Rect(x: 0, y: 0, w: Double(cap.pixelWidth), h: Double(cap.pixelHeight))
    let scr = screenRect ?? full
    print("Finding screen changes...")
    let frames = changeTimes(in: dir.appendingPathComponent("raw.mov"), crop: scr)
    func px(_ x: Double, _ y: Double) -> (Double, Double) { (scr.x + x / sw * scr.w, scr.y + y / sh * scr.h) }

    // Real action times: the first frame that changes after a quiet moment.
    func firstChange(after b: Double, before e: Double) -> Double? {
        for (i, f) in frames.enumerated() where f > b && f <= e {
            if i == 0 || f - frames[i - 1] >= 0.12 { return f }
        }
        return nil
    }
    var events: [Event] = []
    for d in done {
        let b = d.b - first, e = d.e - first
        let st = d.step
        if let p = st.tap {
            let t = firstChange(after: b, before: e + 2).map { max(b, $0 - 0.12) } ?? (e - 0.1)
            events.append(Event(t: t, t1: t, x: p[0], y: p[1], x1: p[0], y1: p[1], drag: false, step: st))
        } else if let p = st.swipe {
            let end = firstChange(after: b, before: e + 2).map { $0 + 0.25 } ?? e
            events.append(Event(t: end - 0.3, t1: end, x: p[0], y: p[1], x1: p[2], y1: p[3], drag: true, step: st))
        } else if let sc = st.scroll {
            let at = sc.at ?? [sw / 2, sh * 0.7]
            let len = (sc.ms ?? 900) / 1000
            let start = firstChange(after: b, before: e + 2).map { $0 - 0.05 } ?? (e - len)
            let y1 = min(max(at[1] - sc.px, sh * 0.1), sh * 0.9)
            events.append(Event(t: start, t1: start + len, x: at[0], y: at[1], x1: at[0], y1: y1, drag: true, step: st))
        }
    }
    let duration = AVURLAsset(url: dir.appendingPathComponent("raw.mov")).duration.seconds

    // Cursor path: glide to each event, press, then rest there.
    var samples: [Sample] = []
    let rest = (sw / 2, sh * 0.62)
    var t = 0.0
    while t <= duration {
        var x = rest.0, y = rest.1, down = false
        let idx = events.firstIndex { t < $0.t1 + 0.12 }
        let from: (Double, Double) = idx.flatMap { $0 > 0 ? (events[$0 - 1].x1, events[$0 - 1].y1) : nil } ?? rest
        if let idx {
            let ev = events[idx]
            if t >= ev.t {
                let f = ev.drag ? min(1, (t - ev.t) / max(ev.t1 - ev.t, 0.01)) : 1
                x = ev.x + (ev.x1 - ev.x) * ease(f); y = ev.y + (ev.y1 - ev.y) * ease(f)
                down = ev.drag ? t <= ev.t1 : true
            } else {
                let f = min(1, max(0, (t - (ev.t - 0.95)) / 0.85))
                x = from.0 + (ev.x - from.0) * ease(f); y = from.1 + (ev.y - from.1) * ease(f)
            }
        } else if let l = events.last { x = l.x1; y = l.y1 }
        let p = px(x, y)
        samples.append(Sample(t: t, x: p.0, y: p.1, down: down, inside: true))
        t += 1.0 / 120
    }

    // Zooms requested by the flow.
    var focus: [Focus] = []
    for ev in events {
        if let z = ev.step.focus {
            let at = ev.step.focusAt ?? [ev.x1, ev.y1]
            let p = px(at[0], at[1])
            focus.append(Focus(a: ev.t - 1.0, b: duration, x: p.0, y: p.1, z: z))
        }
        if ev.step.unfocus == true, !focus.isEmpty {
            focus[focus.count - 1].b = ev.t1 + (ev.step.hold ?? 0.6)
        }
    }
    if let i = focus.indices.last, focus[i].b >= duration { focus[i].b = max(focus[i].a + 1, duration - 1.3) }

    var keep: [(Double, Double)] = [(0, 1.0)]
    for ev in events { keep.append((ev.t - 1.05, ev.t1 + (ev.step.hold ?? 0.6))) }
    let cuts = stillCuts(frames: frames, keep: keep, maxIdle: flow.maxIdle ?? 0.8, duration: duration)

    let crop = screenRect.map { Rect(x: $0.x + 4, y: $0.y + 4, w: $0.w - 8, h: $0.h - 8) }
    let clicks = events.filter { !$0.drag }.map { ev -> Click in let p = px(ev.x, ev.y); return Click(t: ev.t, x: p.0, y: p.1) }
    let session = Session(crop: crop, radius: crop == nil ? nil : 0.16, samples: samples, clicks: clicks,
                          focus: focus, autoZoom: nil, cuts: cuts)
    saveSession(session, in: dir)
    finishTake(dir: dir, noEdit: noEdit)
}

/// Cut still moments longer than maxIdle (by screen changes in `frames`), never inside a `keep` window.
func stillCuts(frames: [Double], keep: [(Double, Double)], maxIdle: Double, duration: Double) -> [[Double]] {
    var cuts: [[Double]] = []
    func addCut(_ a: Double, _ b: Double) {
        var pieces = [(a, b)]
        for k in keep {
            pieces = pieces.flatMap { p -> [(Double, Double)] in
                if k.1 <= p.0 || k.0 >= p.1 { return [p] }
                return [(p.0, k.0), (k.1, p.1)].filter { $0.1 - $0.0 > 0.01 }
            }
        }
        cuts += pieces.filter { $0.1 - $0.0 > 0.25 }.map { [$0.0, $0.1] }
    }
    for i in 1..<max(frames.count, 1) where frames[i] - frames[i - 1] > maxIdle {
        addCut(frames[i - 1] + maxIdle * 0.5, frames[i] - 0.15)
    }
    if let lastKeep = keep.map({ $0.1 }).max(), lastKeep + 0.6 < duration { addCut(lastKeep + 0.6, duration + 1) }
    return cuts
}

/// Still moments to cut from a recorded session, keeping a window around every click. For the editor's "Auto cut idle".
public func idleCuts(dir: URL, session: Session, maxIdle: Double = 0.8) -> [[Double]] {
    let raw = dir.appendingPathComponent("raw.mov")
    let duration = AVURLAsset(url: raw).duration.seconds
    var keep: [(Double, Double)] = [(0, 1.0)]
    for c in sessionClicks(session) { keep.append((c.t - 1.05, c.t + 0.6)) }
    return stillCuts(frames: changeTimes(in: raw, crop: session.crop), keep: keep, maxIdle: maxIdle, duration: duration)
}

private func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
