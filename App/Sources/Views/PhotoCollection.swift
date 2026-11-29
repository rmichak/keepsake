import KeepsakeCore
import SwiftUI

/// Loads the photos for one way of looking at the library and shows them.
struct PhotoBrowser: View {
    @Environment(AppModel.self) private var model
    let scope: AssetScope
    let title: String
    var emptyTitle = "Nothing here"
    var emptyText = ""
    var offerFolders = false

    @State private var assets: [Asset] = []
    @State private var loaded = false
    @AppStorage("hideClutter") private var hideClutter = false

    var body: some View {
        Group {
            if assets.isEmpty && loaded && !hideClutter {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text(emptyText)
                } actions: {
                    if offerFolders {
                        Button("Add Folders…") { model.selection = .folders }.buttonStyle(.borderedProminent)
                    }
                }
            } else {
                PhotoCollection(assets: assets)
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(loaded ? Format.count(assets.count, "item") : "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $hideClutter) { Label("Hide Screenshots", systemImage: hideClutter ? "doc.text.image.fill" : "doc.text.image") }
                    .help("Hide screenshots, receipts and documents")
            }
        }
        .task(id: "\(scope)-\(model.contentVersion)-\(hideClutter)") {
            guard let library = model.library else { return }
            let scope = scope, hide = hideClutter
            let result = await Task.detached(priority: .userInitiated) { (try? library.assets(in: scope, hidingClutter: hide)) ?? [] }.value
            if result != assets { assets = result }
            loaded = true
        }
    }
}

struct PhotoSection: Identifiable {
    let id: String
    let title: String
    let assets: [Asset]
}

/// A scrolling grid of photos, grouped by month, with a full-size viewer on double-click.
struct PhotoCollection: View {
    @Environment(AppModel.self) private var model
    let assets: [Asset]
    var grouped = true

    @State private var sections: [PhotoSection] = []
    @State private var selection = Set<Int64>()
    @State private var viewing: Int64?
    @State private var jumpTo: String?
    @State private var lastSelected: Int64?
    @AppStorage("thumbnailSize") private var size = 160.0

    /// The first month shown for each year, newest year first.
    private var years: [(year: Int, sectionId: String)] {
        var seen = Set<Int>()
        var result: [(Int, String)] = []
        for section in sections {
            guard let year = Int(section.id.split(separator: "-").first ?? ""), seen.insert(year).inserted else { continue }
            result.append((year, section.id))
        }
        return result
    }

    var body: some View {
        ZStack {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.7), spacing: 3)], alignment: .leading, spacing: 3, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.assets) { asset in
                                PhotoCell(asset: asset, selected: selection.contains(asset.id ?? 0))
                                    .gesture(TapGesture(count: 2).onEnded { viewing = asset.id })
                                    .simultaneousGesture(TapGesture().onEnded { select(asset) })
                                    .contextMenu { menu(for: asset) }
                                    .accessibilityElement()
                                    .accessibilityLabel("Photo \(asset.originalName), \(Format.day(asset.takenAt))")
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityIdentifier("photo")
                                    .accessibilityAction { viewing = asset.id }
                            }
                        } header: {
                            if grouped {
                                HStack {
                                    Text(section.title).font(.headline).id(section.id)
                                    Text("\(section.assets.count)").font(.subheadline).foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.bar)
                            }
                        }
                    }
                }
                .padding(.horizontal, 3)
            }
            .onChange(of: jumpTo) { _, target in
                guard let target else { return }
                proxy.scrollTo(target, anchor: .top)
                jumpTo = nil
            }
            }
            .opacity(viewing == nil ? 1 : 0)

            if let viewing, let index = assets.firstIndex(where: { $0.id == viewing }) {
                PhotoViewer(assets: assets, index: index, onMove: { self.viewing = assets[$0].id }, onClose: { self.viewing = nil })
                    .transition(.opacity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if viewing == nil, grouped, years.count > 1 {
                    Menu {
                        ForEach(years, id: \.year) { item in
                            Button(String(item.year)) { jumpTo = item.sectionId }
                        }
                    } label: {
                        Label("Jump to Year", systemImage: "calendar")
                    }
                    .help("Jump to a year")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if viewing == nil {
                    Slider(value: $size, in: 90...320) { Text("Size") }
                        .frame(width: 120)
                        .help("Thumbnail size")
                }
            }
        }
        .task(id: SectionKey(count: assets.count, first: assets.first?.id, last: assets.last?.id, grouped: grouped)) {
            sections = Self.makeSections(assets, grouped: grouped)
            if model.openFirstGroupPhoto, let group = assets.first(where: { $0.faceCount >= 3 }) {
                model.openFirstGroupPhoto = false
                viewing = group.id
            }
        }
    }

    private struct SectionKey: Hashable { var count: Int; var first: Int64?; var last: Int64?; var grouped: Bool }

    static func makeSections(_ assets: [Asset], grouped: Bool) -> [PhotoSection] {
        guard grouped else { return assets.isEmpty ? [] : [PhotoSection(id: "all", title: "", assets: assets)] }
        var sections: [PhotoSection] = []
        var currentKey = ""
        var currentTitle = ""
        var bucket: [Asset] = []
        for asset in assets {
            let key: String, title: String
            if let time = asset.takenAt {
                let c = WallClock.components(time)
                key = "\(c.year)-\(c.month)"
                title = Format.month(time)
            } else {
                key = "none"
                title = "Date unknown"
            }
            if key != currentKey {
                if !bucket.isEmpty { sections.append(PhotoSection(id: currentKey, title: currentTitle, assets: bucket)) }
                bucket = []
                currentKey = key
                currentTitle = title
            }
            bucket.append(asset)
        }
        if !bucket.isEmpty { sections.append(PhotoSection(id: currentKey, title: currentTitle, assets: bucket)) }
        return sections
    }

    private func select(_ asset: Asset) {
        guard let id = asset.id else { return }
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if NSEvent.modifierFlags.contains(.shift), let anchor = lastSelected,
                  let from = assets.firstIndex(where: { $0.id == anchor }), let to = assets.firstIndex(where: { $0.id == id }) {
            for other in assets[min(from, to)...max(from, to)] { if let otherId = other.id { selection.insert(otherId) } }
        } else {
            selection = [id]
        }
        lastSelected = id
    }

    /// Right-clicking a selected photo acts on the whole selection; otherwise just on that photo.
    private func targets(_ asset: Asset) -> [Int64] {
        guard let id = asset.id else { return [] }
        return selection.contains(id) && selection.count > 1 ? Array(selection) : [id]
    }

    private func hideTitle(_ asset: Asset) -> String {
        let n = targets(asset).count
        if asset.hidden { return n > 1 ? "Unhide \(n) Items" : "Unhide" }
        return n > 1 ? "Hide \(n) Items" : "Hide"
    }

    private func exportTitle(_ asset: Asset) -> String {
        let n = targets(asset).count
        return n > 1 ? "Export \(n) Originals…" : "Export Original…"
    }

    private func export(_ asset: Asset) {
        guard let library = model.library else { return }
        let ids = targets(asset)
        let panel = NSOpenPanel()
        panel.title = "Choose where to put the copies"
        panel.prompt = "Export"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let written = try library.export(assetIds: ids, to: folder)
            if written > 0 { NSWorkspace.shared.open(folder) }
        } catch {
            model.message = "Export didn't finish: \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func menu(for asset: Asset) -> some View {
        Button("Open") { viewing = asset.id }
        Button(asset.favorite ? "Remove from Favorites" : "Add to Favorites") {
            guard let library = model.library, let id = asset.id else { return }
            try? library.setFavorite(assetId: id, !asset.favorite)
            model.photosChanged()
        }
        Divider()
        Button("Show in Library Folder") {
            if let library = model.library { NSWorkspace.shared.activateFileViewerSelecting([library.url(for: asset)]) }
        }
        Button("Show Original Location") {
            guard let library = model.library, let id = asset.id else { return }
            let paths = ((try? library.sourcePaths(forAsset: id)) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            if let first = paths.first { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)]) }
        }
        Button(exportTitle(asset)) { export(asset) }
        Divider()
        Button(hideTitle(asset)) {
            guard let library = model.library else { return }
            for id in targets(asset) { try? NearDuplicates.setHidden(library: library, assetId: id, !asset.hidden) }
            selection.removeAll()
            model.photosChanged()
        }
    }
}

struct PhotoCell: View {
    let asset: Asset
    let selected: Bool

    var body: some View {
        Thumbnail(assetId: asset.id ?? 0)
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    Label(asset.duration.map(Format.duration) ?? "", systemImage: "video.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if asset.favorite {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 3) }
            }
            .contentShape(Rectangle())
    }
}
