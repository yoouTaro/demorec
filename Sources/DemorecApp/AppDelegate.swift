import AppKit
import SwiftUI

/// What the main window shows: Home, or the editor for one take.
@MainActor
final class AppState: ObservableObject {
    @Published var editor: EditorModel?
    var onTitle: (String) -> Void = { _ in }

    func open(_ dir: URL) {
        let m = EditorModel(dir: dir)
        editor = m
        onTitle(dir.lastPathComponent)
        Task { await m.load() }
    }

    func home() {
        editor?.player.pause()
        editor = nil
        onTitle("Demorec")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    var window: NSWindow!
    var recorder: RecordController!

    func applicationDidFinishLaunching(_ n: Notification) {
        recorder = RecordController(window: { [unowned self] in window }, open: { [unowned self] in state.open($0) })
        let host = NSHostingController(rootView: RootView(state: state, record: { [unowned self] in recorder.begin() }))
        window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1180, height: 800))
        window.title = "Demorec"
        window.minSize = NSSize(width: 900, height: 620)
        window.center()
        state.onTitle = { [unowned self] in window.title = $0 }
        buildMenu()
        if CommandLine.arguments.count > 1 {
            state.open(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // The main window hides while recording and the picker's window closes, so never quit on "last window closed".
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon while recording stops the take.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recorder.isRecording { recorder.stop(); return false }
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem()
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            main.addItem(top)
        }
        let record = NSMenuItem(title: "Record", action: #selector(record), keyEquivalent: "r")
        let stop = NSMenuItem(title: "Stop Recording", action: #selector(stop), keyEquivalent: "2")
        stop.keyEquivalentModifierMask = [.command, .shift]
        record.target = self
        stop.target = self
        add("Demorec", [NSMenuItem(title: "Quit Demorec", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
        add("Take", [record, stop])
        NSApp.mainMenu = main
    }

    @objc private func record() { recorder.begin() }
    @objc private func stop() { recorder.stop() }
}
