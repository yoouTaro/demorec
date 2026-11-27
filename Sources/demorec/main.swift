import AppKit
import DemorecCore
import Foundation

let usage = """
demorec: screen recordings with a big cursor, click dots and smooth zoom.

  demorec record [window]          Record any app window while you use the mouse. Ctrl+C to stop.
                                   No name: pick from a list. Clicks zoom in and out.
      --no-zoom                    Don't zoom on clicks.
      --no-edit                    Render final.mp4 right away instead of opening the editor (also for run).
  demorec run <flow.json>          Drive a simulator with agent-device from a flow file and record it.
      --driver <path>              agent-device command (or set DEMOREC_DRIVER).
  demorec render <session dir>     Render session.json + raw.mov again into final.mp4.

Output goes to ~/Movies/demorec/<name>-<time>/final.mp4 (1080x1920, or 1920x1080 for wide windows, 60fps).
"""

_ = NSApplication.shared
var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}

switch args.first ?? "help" {
case "record":
    let noZoom = flag("--no-zoom"), noEdit = flag("--no-edit")
    let q = args.count > 1 ? args[1] : nil
    Task { await record(query: q, zoom: !noZoom, noEdit: noEdit) }
    RunLoop.main.run()
case "run":
    let driver = option("--driver"), noEdit = flag("--no-edit")
    guard args.count > 1 else { fail(usage) }
    let path = args[1]
    Task { await runFlow(path: path, driverOverride: driver, noEdit: noEdit); exit(0) }
    RunLoop.main.run()
case "render":
    guard args.count > 1 else { fail(usage) }
    renderFinal(dir: URL(fileURLWithPath: args[1]))
default:
    print(usage)
}
