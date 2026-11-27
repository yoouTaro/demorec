import AppKit
import SwiftUI

/// Receives NSColorPanel changes and forwards them as hex.
@MainActor private final class PanelTarget: NSObject {
    var onChange: (String) -> Void = { _ in }
    @objc func changed(_ sender: NSColorPanel) { onChange(Color(nsColor: sender.color).hex) }
}

/// Swatch button + popover with presets, hex field and a "Custom…" system panel.
/// `hex` is set (and saved) at once for presets and typed hex; `live` is used for the system panel (debounced by the caller).
struct ColorField: View {
    @Binding var hex: String
    let presets: [String]
    let live: (String) -> Void
    @State private var open = false
    @State private var text = ""
    @State private var target = PanelTarget()

    var body: some View {
        Button { text = hex; open = true } label: {
            Capsule().fill(Color(hex: hex))
                .frame(width: 44, height: 20)
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.2)) }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 5), spacing: 8) {
                    ForEach(presets, id: \.self) { p in
                        Button { hex = p; open = false } label: {
                            Circle().fill(Color(hex: p))
                                .frame(width: 24, height: 24)
                                .overlay { Circle().strokeBorder(Color.primary.opacity(0.2)) }
                                .padding(2)
                                .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2).opacity(sameHex(p, hex) ? 1 : 0) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("#RRGGBB", text: $text)
                        .font(.system(.body, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                        .onSubmit { apply() }
                    Button("Custom…") { showPanel() }.controlSize(.small)
                }
            }
            .padding(12)
        }
    }

    private func sameHex(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    private func apply() {
        var t = text.trimmingCharacters(in: .whitespaces)
        if !t.hasPrefix("#") { t = "#" + t }
        guard t.count == 7, UInt32(t.dropFirst(), radix: 16) != nil else { return }
        hex = t.uppercased(); open = false
    }

    private func showPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(Color(hex: hex))
        target.onChange = { h in hex = h; text = h; live(h) }
        panel.setTarget(target)
        panel.setAction(#selector(PanelTarget.changed(_:)))
        open = false
        panel.makeKeyAndOrderFront(nil)
    }
}
