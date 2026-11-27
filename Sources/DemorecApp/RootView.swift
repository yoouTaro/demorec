import AVFoundation
import SwiftUI

struct RootView: View {
    @ObservedObject var state: AppState
    let record: () -> Void

    var body: some View {
        if let m = state.editor {
            EditorView(model: m)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button { state.home() } label: { Image(systemName: "chevron.left") }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { m.autoCutIdle() } label: {
                            if m.cutting { ProgressView().controlSize(.mini) } else { Label("Cut idle", systemImage: "scissors") }
                        }
                        .buttonStyle(BarButton()).disabled(m.cutting)
                        .help("Cut the moments where nothing changes on screen")
                        Button { m.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                            .buttonStyle(BarButton(prominent: true))
                            .disabled(m.exportState != nil)
                    }
                    .hiddenSharedBackground()
                }
        } else {
            HomeView(record: record, open: state.open)
        }
    }
}

struct Take: Identifiable {
    let dir: URL
    let date: Date
    var id: URL { dir }
}

func loadTakes() -> [Take] {
    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/demorec")
    let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    return dirs.compactMap { d in
        guard FileManager.default.fileExists(atPath: d.appendingPathComponent("session.json").path) else { return nil }
        let raw = try? d.appendingPathComponent("raw.mov").resourceValues(forKeys: [.contentModificationDateKey])
        return Take(dir: d, date: raw?.contentModificationDate ?? .distantPast)
    }.sorted { $0.date > $1.date }
}

struct HomeView: View {
    let record: () -> Void
    let open: (URL) -> Void
    @State private var takes: [Take] = []
    @State private var toDelete: Take?

    var body: some View {
        VStack(spacing: 24) {
            Button(action: record) {
                Label("Record", systemImage: "record.circle")
                    .font(.title2.weight(.semibold))
                    .padding(.horizontal, 36).padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 16)], spacing: 16) {
                    ForEach(takes) { t in
                        TakeCard(take: t, open: open)
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.dir]) }
                                Button("Delete") { toDelete = t }
                            }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { takes = loadTakes() }
        .alert("Delete this take?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let t = toDelete {
                    try? FileManager.default.trashItem(at: t.dir, resultingItemURL: nil)
                    takes.removeAll { $0.id == t.id }
                }
                toDelete = nil
            }
            Button("Cancel", role: .cancel) { toDelete = nil }
        } message: {
            Text(toDelete?.dir.lastPathComponent ?? "")
        }
    }
}

struct TakeCard: View {
    let take: Take
    let open: (URL) -> Void
    @State private var hover = false

    var body: some View {
        Button { open(take.dir) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Thumb(dir: take.dir)
                    .aspectRatio(16.0 / 10, contentMode: .fit)
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(hover ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: hover ? 2 : 1) }
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(take.dir.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(take.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct Thumb: View {
    let dir: URL
    @State private var image: CGImage?

    var body: some View {
        Color(white: 0.12)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task { image = await frames(of: dir.appendingPathComponent("raw.mov"), at: [0.1], height: 320).first }
    }
}

/// First-frame style thumbnails of `url` at the given source times.
func frames(of url: URL, at times: [Double], height: CGFloat) async -> [CGImage] {
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    g.maximumSize = CGSize(width: height * 4, height: height)
    g.appliesPreferredTrackTransform = true
    g.requestedTimeToleranceBefore = .positiveInfinity
    g.requestedTimeToleranceAfter = .positiveInfinity
    var out: [CGImage] = []
    for await r in g.images(for: times.map { CMTime(seconds: $0, preferredTimescale: 600) }) {
        if case .success(_, let img, _) = r { out.append(img) }
    }
    return out
}

/// Small toolbar button with gently rounded corners (the system toolbar style is a big pill).
struct BarButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12, weight: prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(prominent ? Color.accentColor : Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(prominent ? 0 : 0.1)))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

extension ToolbarContent {
    /// macOS 26 wraps toolbar items in a big glass pill; hide it there so BarButton's own shape shows.
    @ToolbarContentBuilder func hiddenSharedBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}
