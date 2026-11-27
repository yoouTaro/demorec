import AppKit
import DemorecCore
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.13))
                    PreviewView(player: model.player)
                        .aspectRatio(model.canvas.width / model.canvas.height, contentMode: .fit)
                        .overlay {
                            GeometryReader { g in
                                if let p = model.spot {
                                    SpotRing()
                                        .position(x: p.x * g.size.width, y: p.y * g.size.height)
                                        .gesture(DragGesture(coordinateSpace: .named("preview"))
                                            .onChanged { model.dragSpot(to: CGPoint(x: $0.location.x / g.size.width, y: $0.location.y / g.size.height)) }
                                            .onEnded { _ in model.endSpotDrag() })
                                }
                            }
                            .coordinateSpace(name: "preview")
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        .padding(20)
                }
                .overlay(alignment: .bottom) {
                    if model.cutting || model.toast != nil {
                        HStack(spacing: 12) {
                            if model.cutting { ProgressView().controlSize(.small) }
                            Text(model.cutting ? "Finding idle moments…" : model.toast ?? "").font(.callout)
                            if model.canUndoCut { Button("Undo") { model.undoAutoCut() }.buttonStyle(.link) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 28)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3), value: model.toast)
                .animation(.spring(duration: 0.3), value: model.cutting)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                InspectorView(model: model).frame(width: 330)
            }
            Divider()
            HStack(spacing: 10) {
                Button { model.togglePlay() } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 16)
                }
                .buttonStyle(.borderless)
                Button { model.split() } label: { Label("Split", systemImage: "scissors") }
                    .buttonStyle(.borderless)
                if model.selectedClip?.removed == true {
                    Button { model.toggleSelectedRemoved() } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                }
                Text("\(clock(model.time)) / \(clock(model.totalTime))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            TimelineView(model: model).padding(.horizontal, 16).padding(.bottom, 12)
            // keyboard shortcuts
            Group {
                Button("") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("") { model.split() }.keyboardShortcut("s", modifiers: [])
                Button("") { model.split() }.keyboardShortcut("b", modifiers: .command)
                Button("") { model.toggleSelectedRemoved() }.keyboardShortcut(.delete, modifiers: [])
                Button("") { model.toggleSelectedRemoved() }.keyboardShortcut(.deleteForward, modifiers: [])
                Button("") { model.selClip = nil; model.selected = nil }.keyboardShortcut(.escape, modifiers: [])
                Button("") { model.undo() }.keyboardShortcut("z", modifiers: .command)
                Button("") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            .frame(width: 0, height: 0).opacity(0)
        }
        .sheet(isPresented: Binding(get: { model.exportState != nil }, set: { if !$0 { model.closeExport() } })) {
            ExportSheet(model: model).interactiveDismissDisabled()
        }
    }
}

struct ExportSheet: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 16) {
            switch model.exportState {
            case .done(let d): done(d)
            default: running
            }
        }
        .padding(24).frame(width: 340)
    }

    var running: some View {
        let p = model.progress ?? 0
        return VStack(spacing: 16) {
            Text("Exporting").font(.headline)
            ProgressView(value: p)
            Text("\(Int(p * 100))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Button("Cancel") { model.closeExport() }.keyboardShortcut(.cancelAction)
        }
    }

    func done(_ d: ExportDone) -> some View {
        VStack(spacing: 14) {
            Text("Exported").font(.headline)
            if let t = d.thumb {
                Image(nsImage: NSImage(cgImage: t, size: .zero)).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 180).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(spacing: 2) {
                Text(d.url.lastPathComponent).font(.body.weight(.medium))
                Text(String(format: "%.1f MB · %@", d.megabytes, clock(d.duration))).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([d.url])
                    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
                }
                Button("Open") { NSWorkspace.shared.open(d.url) }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([d.url as NSURL])
                }
            }
            .controlSize(.small)
            Button("Done") { model.closeExport() }.keyboardShortcut(.defaultAction)
        }
    }
}

struct InspectorView: View {
    @ObservedObject var model: EditorModel
    @State private var closed: Set<String> = []
    private let labelWidth: CGFloat = 64

    var body: some View {
        let st = model.style
        ScrollView {
            VStack(spacing: 0) {
                section("Background", "photo") {
                    row("Type") {
                        Picker("", selection: Binding(get: { st.background }, set: { v in model.setStyle { $0.background = v } })) {
                            Text("None").tag("none"); Text("Gradient").tag("gradient"); Text("Color").tag("color"); Text("Image").tag("image")
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    switch st.background {
                    case "gradient":
                        row("Gradient") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 24, maximum: 24), spacing: 8)], alignment: .leading, spacing: 8) {
                                ForEach(Array(Style.gradients.enumerated()), id: \.offset) { i, g in
                                    Button { model.setStyle { $0.gradient = i } } label: {
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(LinearGradient(colors: [Color(hex: g.0), Color(hex: g.1)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                            .frame(width: 24, height: 24)
                                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)) }
                                            .padding(2)
                                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).opacity(st.gradient == i ? 1 : 0) }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    case "color":
                        row("Color") {
                            ColorField(hex: Binding(get: { st.color }, set: { v in model.setStyle { $0.color = v } }),
                                       presets: ["#1C1C1E", "#000000", "#2C2C2E", "#F2F2F7", "#FFFFFF", "#0A84FF", "#5E5CE6", "#30B0C7", "#34C759", "#FF9F0A"],
                                       live: { h in model.setStyleDebounced { $0.color = h } })
                        }
                    case "image":
                        row("Image") {
                            HStack {
                                Button("Choose…") { chooseImage() }.controlSize(.small)
                                if let p = st.image { Text(URL(fileURLWithPath: p).lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                            }
                        }
                    default: EmptyView()
                    }
                    if st.background != "none" {
                        slider("Padding", value: st.padding, in: 0...0.2, fmt: { "\(Int(($0 * 100).rounded()))%" }) { v in model.updateStyle { $0.padding = v } }
                    }
                    slider("Corners", value: st.radius ?? model.session?.radius ?? 0.012, in: 0...0.06, fmt: { "\(Int(($0 * 100).rounded()))%" }) { v in model.updateStyle { $0.radius = v } }
                    if st.background != "none" {
                        row("Shadow") {
                            Toggle("", isOn: Binding(get: { st.shadow }, set: { v in model.setStyle { $0.shadow = v } }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
                section("Cursor", "cursorarrow") {
                    row("Style") {
                        Picker("", selection: Binding(get: { st.cursor }, set: { v in model.setStyle { $0.cursor = v } })) {
                            Text("White arrow").tag("white"); Text("Black arrow").tag("black"); Text("macOS arrow").tag("arrow-mac")
                            Text("Hand").tag("hand"); Text("Crosshair").tag("crosshair"); Text("I-beam").tag("ibeam")
                            Text("Custom image…").tag("image"); Text("Hidden").tag("hidden")
                        }
                        .labelsHidden()
                    }
                    if st.cursor == "image" {
                        row("Image") {
                            HStack {
                                Button("Choose…") { chooseCursor() }.controlSize(.small)
                                if let p = st.cursorImage { Text(URL(fileURLWithPath: p).lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                            }
                        }
                        if let p = st.cursorImage, let im = NSImage(contentsOfFile: p) {
                            row("Tip") {
                                HotspotEditor(image: im, hotspot: st.cursorHotspot ?? [0, 0],
                                              move: { h in model.updateStyle { $0.cursorHotspot = h } }, end: { model.commit() })
                            }
                        }
                    }
                    slider("Size", value: st.cursorSize, in: 0.5...4, fmt: { String(format: "%.1f×", $0) }) { v in model.updateStyle { $0.cursorSize = v } }
                }
                section("Clicks", "hand.tap") {
                    row("Style") {
                        Picker("", selection: Binding(get: { st.click }, set: { v in model.setStyle { $0.click = v } })) {
                            Text("Dot").tag("dot"); Text("Ring").tag("ring"); Text("None").tag("none")
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    row("Color") {
                        ColorField(hex: Binding(get: { st.clickColor }, set: { v in model.setStyle { $0.clickColor = v } }),
                                   presets: ["#FFD61A", "#FF3B30", "#FF9500", "#34C759", "#30B0C7", "#0A84FF", "#BF5AF2", "#FF2D55", "#FFFFFF", "#000000"],
                                   live: { h in model.setStyleDebounced { $0.clickColor = h } })
                    }
                    slider("Size", value: st.clickSize, in: 0.5...4, fmt: { String(format: "%.1f×", $0) }) { v in model.updateStyle { $0.clickSize = v } }
                }
                if let i = model.selected, i < model.clicks.count {
                    section("Zoom", "plus.magnifyingglass") { zoom(model.clicks[i]) }
                }
                section("Export", "film") {
                    row("Quality") {
                        Picker("", selection: Binding(get: { st.scale >= 2 ? 2.0 : 1.0 }, set: { v in model.setStyle { $0.scale = v } })) {
                            Text("1080p").tag(1.0); Text("4K").tag(2.0)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    func section<C: View>(_ title: String, _ icon: String, @ViewBuilder content: () -> C) -> some View {
        let open = !closed.contains(title)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if open { closed.insert(title) } else { closed.remove(title) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                    Text(title).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content() }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .bottom) { Divider() }
    }

    func row<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: labelWidth, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func slider(_ title: String, value: Double, in r: ClosedRange<Double>, fmt: @escaping (Double) -> String, set: @escaping (Double) -> Void) -> some View {
        row(title) {
            HStack(spacing: 8) {
                Slider(value: Binding(get: { min(max(value, r.lowerBound), r.upperBound) }, set: set), in: r) { if !$0 { model.commit() } }
                    .controlSize(.small)
                Text(fmt(min(max(value, r.lowerBound), r.upperBound))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }

    @ViewBuilder func zoom(_ c: Click) -> some View {
        let f = model.focusIndex(c).flatMap { model.session?.focus?[$0] }
        row("Zoom") {
            Toggle("", isOn: Binding(get: { f != nil }, set: { model.setZoom($0, click: c) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        if let f {
            slider("Level", value: f.z, in: 1.2...2.5, fmt: { String(format: "%.1f×", $0) }) { model.updateFocus(click: c, level: $0) }
            slider("Hold", value: min(max(f.b - c.t, 0.5), 5), in: 0.5...5, fmt: { String(format: "%.1f s", $0) }) { model.updateFocus(click: c, hold: $0) }
            if model.spotMoved { Button("Reset spot") { model.resetSpot() }.controlSize(.small) }
        }
    }

    func chooseCursor() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .pdf, .svg]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { model.setStyle { $0.cursorImage = u.path; $0.cursorHotspot = nil } }
    }

    func chooseImage() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { model.setStyle { $0.image = u.path } }
    }
}

/// Crosshair ring marking the zoom focus; drag to move.
struct SpotRing: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 2).frame(width: 28, height: 28)
            Path { p in
                p.move(to: CGPoint(x: 18, y: 0)); p.addLine(to: CGPoint(x: 18, y: 8))
                p.move(to: CGPoint(x: 18, y: 28)); p.addLine(to: CGPoint(x: 18, y: 36))
                p.move(to: CGPoint(x: 0, y: 18)); p.addLine(to: CGPoint(x: 8, y: 18))
                p.move(to: CGPoint(x: 28, y: 18)); p.addLine(to: CGPoint(x: 36, y: 18))
            }
            .stroke(.white, lineWidth: 2).frame(width: 36, height: 36)
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

/// Cursor image on a checkerboard-ish dark backdrop with a red crosshair at the tip; click or drag to move it.
struct HotspotEditor: View {
    let image: NSImage
    let hotspot: [Double]
    let move: ([Double]) -> Void
    let end: () -> Void
    private let box: CGFloat = 96

    var body: some View {
        let sz = image.size, f = min(box / max(sz.width, 1), box / max(sz.height, 1))
        let w = sz.width * f, h = sz.height * f
        let fx = hotspot.count == 2 ? hotspot[0] : 0, fy = hotspot.count == 2 ? hotspot[1] : 0
        ZStack {
            Checker().frame(width: box, height: box).clipShape(RoundedRectangle(cornerRadius: 6))
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().frame(width: w, height: h)
                Path { p in
                    let x = fx * w, y = fy * h
                    p.move(to: CGPoint(x: x - 6, y: y)); p.addLine(to: CGPoint(x: x + 6, y: y))
                    p.move(to: CGPoint(x: x, y: y - 6)); p.addLine(to: CGPoint(x: x, y: y + 6))
                }
                .stroke(.red, lineWidth: 1.5)
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { move([min(max($0.location.x / w, 0), 1), min(max($0.location.y / h, 0), 1)]) }
                .onEnded { _ in end() })
        }
        .frame(width: box, height: box)
    }
}

struct Checker: View {
    var body: some View {
        Canvas { c, size in
            let s: CGFloat = 8
            for i in 0..<Int(size.width / s) + 1 {
                for j in 0..<Int(size.height / s) + 1 {
                    c.fill(Path(CGRect(x: CGFloat(i) * s, y: CGFloat(j) * s, width: s, height: s)), with: .color(Color(white: (i + j) % 2 == 0 ? 0.25 : 0.35)))
                }
            }
        }
    }
}
