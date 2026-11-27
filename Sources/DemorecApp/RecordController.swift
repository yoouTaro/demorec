import AppKit
import Carbon.HIToolbox
import DemorecCore
import ScreenCaptureKit
import SwiftUI

extension Notification.Name { static let stopHotkey = Notification.Name("demorec.stopHotkey") }

@MainActor
final class RecordController: NSObject, SCContentSharingPickerObserver {
    private let window: () -> NSWindow
    private let open: (URL) -> Void
    private var recorder: Recorder?
    private var panel: NSPanel?
    private var status: NSStatusItem?
    var isRecording: Bool { recorder != nil }
    private var hotKey: EventHotKeyRef?
    private var stopping = false

    init(window: @escaping () -> NSWindow, open: @escaping (URL) -> Void) {
        self.window = window
        self.open = open
        super.init()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            NotificationCenter.default.post(name: .stopHotkey, object: nil)
            return noErr
        }, 1, &spec, nil, nil)
        NotificationCenter.default.addObserver(forName: .stopHotkey, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    // MARK: pick

    func begin() {
        guard recorder == nil else { return }
        let picker = SCContentSharingPicker.shared
        var c = SCContentSharingPickerConfiguration()
        c.allowedPickerModes = .singleWindow
        c.excludedBundleIDs = Bundle.main.bundleIdentifier.map { [$0] } ?? []
        picker.defaultConfiguration = c
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    private func endPicker() {
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await self.start(filter) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.endPicker() }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in self.endPicker(); self.alert(error) }
    }

    // MARK: record

    private func start(_ filter: SCContentFilter) async {
        endPicker()
        guard recorder == nil else { return }
        do {
            let r = try Recorder(filter: filter)
            recorder = r
            try await r.start()
            RegisterEventHotKey(UInt32(kVK_ANSI_2), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x64656d6f, id: 1),
                                GetApplicationEventTarget(), 0, &hotKey)
            window().orderOut(nil)
            showPanel()
        } catch {
            recorder = nil
            alert(error)
        }
    }

    @objc private func stopClicked() { stop() }

    func stop() {
        guard let r = recorder, !stopping else { return }
        stopping = true
        Task {
            do {
                let dir = try await r.stop()
                finish()
                open(dir)
            } catch {
                finish()
                alert(error)
            }
        }
    }

    private func finish() {
        stopping = false
        recorder = nil
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        panel?.close()
        panel = nil
        if let status { NSStatusBar.system.removeStatusItem(status) }
        status = nil
        window().makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showPanel() {
        let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar
        p.hidesOnDeactivate = false   // panels hide when the app loses focus, which is always while recording
        p.isFloatingPanel = true
        p.hasShadow = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: PanelView(start: Date(), stop: { [weak self] in self?.stop() }))
        p.contentView = host
        p.setContentSize(host.fittingSize)
        if let f = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - p.frame.height - 12))
        }
        p.orderFrontRegardless()
        panel = p
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
        item.button?.contentTintColor = .systemRed
        item.button?.target = self
        item.button?.action = #selector(stopClicked)
        status = item
    }

    private func alert(_ error: Error) {
        let a = NSAlert()
        a.messageText = "Recording failed"
        a.informativeText = error.localizedDescription
        a.runModal()
    }
}

struct PanelView: View {
    let start: Date
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: stop) {
                Label("Stop", systemImage: "stop.fill").foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            Text(start, style: .timer).monospacedDigit()
        }
        .padding(10)
        .background(.regularMaterial, in: Capsule())
    }
}
