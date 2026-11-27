import AppKit
import Foundation

/// After a take is saved: open the editor (the DemorecApp next to this binary) and return, or render final.mp4.
public func finishTake(dir: URL, noEdit: Bool) {
    if !noEdit {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if let bundle = ["/Applications/Demorec.app", home + "/Applications/Demorec.app"].first(where: { FileManager.default.fileExists(atPath: $0) }) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", bundle, "--args", dir.path]
            do { try p.run(); p.waitUntilExit(); print("Editing \(dir.path)"); return } catch { print("Couldn't open the editor: \(error.localizedDescription)") }
        }
        let app = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("DemorecApp")
        if FileManager.default.isExecutableFile(atPath: app.path) {
            let p = Process()
            p.executableURL = app
            p.arguments = [dir.path]
            do { try p.run(); print("Editing \(dir.path)"); return } catch { print("Couldn't open the editor: \(error.localizedDescription)") }
        }
    }
    renderFinal(dir: dir)
}

/// exportFinal with progress on stdout; exits on error.
public func renderFinal(dir: URL) {
    do {
        let url = try exportFinal(dir: dir) { print("Rendering \(Int($0 * 100))%", terminator: "\r"); fflush(stdout) }
        print("Done: \(url.path)")
    } catch { fail("\(error.localizedDescription)") }
}

/// Mouse-driven recording of any window.
@MainActor public func record(query: String?, zoom: Bool, noEdit: Bool = false) async {
    let win = if let query { await WindowCapture.find(query) } else { await WindowCapture.pick() }
    let rec = Recorder(window: win, zoom: zoom)
    do { try await rec.start() } catch { fail("\(error.localizedDescription)") }
    print("Recording \"\(rec.appName)\" (\(Int(rec.pixelSize.width))x\(Int(rec.pixelSize.height))). Press Ctrl+C to stop.")

    signal(SIGINT, SIG_IGN)
    let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sig.setEventHandler {
        print("\nStopping...")
        Task { @MainActor in
            do {
                finishTake(dir: try await rec.stop(), noEdit: noEdit)
                exit(0)
            } catch { fail("\(error.localizedDescription)") }
        }
    }
    sig.resume()
    keepAlive.append(sig)
}

nonisolated(unsafe) var keepAlive: [AnyObject] = []
