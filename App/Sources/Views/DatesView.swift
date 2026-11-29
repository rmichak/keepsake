import KeepsakeCore
import SwiftUI

/// Photos whose date isn't known, and dates read from the pictures themselves, for the user
/// to settle. A file name, folder name or the file's own timestamp is only ever a suggestion
/// here: nothing gets that date until the user says it's right.
struct DatesView: View {
    @Environment(AppModel.self) private var model

    enum Tab: String, CaseIterable, Identifiable {
        case unknown, printed, saved
        var id: String { rawValue }
    }

    struct Change {
        let before: Library.DateSnapshot
        let text: String
    }

    struct DateGroup: Identifiable {
        let id: String
        let title: String
        let detail: String
        let assets: [Asset]
        /// Every photo in it has a suggested date that can be accepted.
        let suggested: Bool
    }

    @State private var tab: Tab = .unknown
    @State private var assets: [Asset] = []
    @State private var groups: [DateGroup] = []
    @State private var counts: (unknown: Int, printed: Int, saved: Int) = (0, 0, 0)
    @State private var loaded = false
    @State private var selection = Set<Int64>()
    @State private var lastSelected: Int64?
    @State private var viewing: Int64?
    @State private var lastChange: Change?
    @State private var settingDate: [Int64]?
    @State private var newDate = Date()
    @AppStorage("thumbnailSize") private var size = 160.0

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header
                if let lastChange { undoBanner(lastChange) }
                if !selection.isEmpty { selectionBar }
                Divider()
                if assets.isEmpty && loaded {
                    empty
                } else {
                    grid
                }
            }
            .opacity(viewing == nil ? 1 : 0)

            if let viewing, let index = assets.firstIndex(where: { $0.id == viewing }) {
                PhotoViewer(assets: assets, index: index, onMove: { self.viewing = assets[$0].id },
                            onClose: { self.viewing = nil; Task { await load() } })
                    .transition(.opacity)
            }
        }
        .navigationTitle("Dates to Check")
        .navigationSubtitle(loaded ? Format.count(assets.count, "item") : "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if viewing == nil {
                    Slider(value: $size, in: 90...320) { Text("Size") }.frame(width: 120).help("Thumbnail size")
                }
            }
        }
        // While a photo is open, the list stays as it is so the viewer doesn't jump; it catches up on closing.
        .task(id: "\(tab)-\(model.contentVersion)") { if viewing == nil { await load() } }
        .onChange(of: tab) { selection.removeAll(); lastChange = nil }
        .sheet(isPresented: Binding(get: { settingDate != nil }, set: { if !$0 { settingDate = nil } })) { dateSheet }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Show", selection: $tab) {
                Text("Date Unknown (\(counts.unknown.formatted()))").tag(Tab.unknown)
                Text("Printed on the Photo (\(counts.printed.formatted()))").tag(Tab.printed)
                Text("Last-Saved Date Only (\(counts.saved.formatted()))").tag(Tab.saved)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("dates.tab")
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var explanation: String {
        switch tab {
        case .unknown:
            return "These photos don't record when they were taken. Where the file name, the folder or the file's own date suggests a date, it's shown on each group: use it if it's right, or set the date yourself. Select photos to act on just those. Files are never changed."
        case .printed:
            return "These dates were read from the date printed on the picture, as film cameras stamp it. If one is wrong, select it and choose Not That Date, or set the right one."
        case .saved:
            return "These photos only record when the file was last saved. That may be when it was edited or scanned rather than taken."
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(tab == .unknown ? "Every photo has a date" : "Nothing here", systemImage: "calendar.badge.checkmark")
        } description: {
            switch tab {
            case .unknown: Text("Photos land here when they don't say when they were taken.")
            case .printed: Text("Keepsake looks for a date printed on each photo that has none of its own. Any it finds appear here.")
            case .saved: Text("No photo is dated only by when its file was last saved.")
            }
        }
    }

    private func undoBanner(_ change: Change) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(change.text)
            Spacer()
            Button("Undo") { undo(change) }
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityIdentifier("dates.undo")
            Button { lastChange = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.green.opacity(0.1))
    }

    private var selectionBar: some View {
        let ids = Array(selection)
        let picked = assets.filter { selection.contains($0.id ?? 0) }
        return HStack(spacing: 10) {
            Text("\(Format.count(ids.count, "photo")) selected").font(.callout.weight(.semibold))
            Spacer()
            actions(for: ids, assets: picked)
            Button("Deselect") { selection.removeAll() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private func actions(for ids: [Int64], assets picked: [Asset]) -> some View {
        switch tab {
        case .unknown:
            if picked.contains(where: { $0.suggestedTakenAt != nil }) {
                Button("Use Suggested Date") { accept(ids) }.accessibilityIdentifier("dates.accept")
                Button("Not That Date") { dismiss(ids) }.accessibilityIdentifier("dates.dismiss")
            }
        case .printed, .saved:
            Button("Not That Date") { forget(ids) }.accessibilityIdentifier("dates.forget")
        }
        Button("Set Date…") { askDate(for: ids, near: picked.first) }.accessibilityIdentifier("dates.set")
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.7), spacing: 3)], alignment: .leading, spacing: 3,
                      pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.assets) { asset in
                            PhotoCell(asset: asset, selected: selection.contains(asset.id ?? 0))
                                .gesture(TapGesture(count: 2).onEnded { viewing = asset.id })
                                .simultaneousGesture(TapGesture().onEnded { select(asset, in: group) })
                                .contextMenu { menu(for: asset) }
                                .help(tileHelp(asset))
                                .accessibilityElement()
                                .accessibilityLabel("Photo \(asset.originalName), \(tileHelp(asset))")
                                .accessibilityAddTraits(selection.contains(asset.id ?? 0) ? [.isButton, .isSelected] : .isButton)
                                .accessibilityIdentifier("dates.photo")
                                .accessibilityAction { viewing = asset.id }
                        }
                    } header: {
                        groupHeader(group)
                    }
                }
            }
            .padding(.horizontal, 3)
        }
    }

    private func groupHeader(_ group: DateGroup) -> some View {
        let ids = group.assets.compactMap(\.id)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(group.title).font(.headline)
                Text(group.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if tab == .unknown, group.suggested {
                Button(ids.count == 1 ? "Use This Date" : "Use These Dates") { accept(ids) }
                    .accessibilityIdentifier("dates.group.accept")
            }
            Button(ids.count == 1 ? "Set Date…" : "Set One Date for All…") { askDate(for: ids, near: group.assets.first) }
                .accessibilityIdentifier("dates.group.set")
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder
    private func menu(for asset: Asset) -> some View {
        let ids = targets(asset)
        let picked = assets.filter { ids.contains($0.id ?? 0) }
        Button("Open") { viewing = asset.id }
        Divider()
        actions(for: ids, assets: picked)
    }

    private var dateSheet: some View {
        let count = settingDate?.count ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            Text(count == 1 ? "When was this photo taken?" : "When were these \(count) photos taken?").font(.headline)
            DatePicker("Date", selection: $newDate, displayedComponents: .date)
                .datePickerStyle(.field)
                .accessibilityIdentifier("dates.picker")
            Text("Only Keepsake's record changes; the files are left exactly as they are.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { settingDate = nil }.keyboardShortcut(.cancelAction)
                Button("Set Date") { saveDate() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("dates.save")
            }
        }
        .padding(18)
        .frame(width: 340)
    }

    // MARK: Behaviour

    private func tileHelp(_ asset: Asset) -> String {
        if asset.takenAt != nil { return Format.when(asset) }
        guard let suggested = asset.suggestedTakenAt, let source = asset.suggestedDateSource else { return "Date unknown, nothing suggested" }
        return "Date unknown. \(Format.clueSentence(source)) \(Format.clueDate(suggested, source))"
    }

    private func targets(_ asset: Asset) -> [Int64] {
        guard let id = asset.id else { return [] }
        return selection.contains(id) && selection.count > 1 ? Array(selection) : [id]
    }

    private func select(_ asset: Asset, in group: DateGroup) {
        guard let id = asset.id else { return }
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if NSEvent.modifierFlags.contains(.shift), let anchor = lastSelected,
                  let from = assets.firstIndex(where: { $0.id == anchor }), let to = assets.firstIndex(where: { $0.id == id }) {
            for other in assets[min(from, to)...max(from, to)] { if let otherId = other.id { selection.insert(otherId) } }
        } else {
            selection = selection == [id] ? [] : [id]
        }
        lastSelected = id
    }

    private func askDate(for ids: [Int64], near asset: Asset?) {
        guard !ids.isEmpty else { return }
        // Start from what's suggested, or the date there is, so a small correction is quick.
        let time = asset?.takenAt ?? asset?.suggestedTakenAt
        newDate = time.map { Date(timeIntervalSince1970: $0 - Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: $0)))) } ?? Date()
        settingDate = ids
    }

    private func saveDate() {
        guard let ids = settingDate else { return }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: newDate)
        settingDate = nil
        guard let year = c.year, let month = c.month, let day = c.day, let time = WallClock.make(year: year, month: month, day: day) else { return }
        change(ids, "Set \(Format.count(ids.count, "photo")) to \(Format.dayLong(time))") { try $0.setDates(assetIds: ids, takenAt: time) }
    }

    private func accept(_ ids: [Int64]) {
        let n = assets.filter { ids.contains($0.id ?? 0) && $0.suggestedTakenAt != nil }.count
        change(ids, "Used the suggested date for \(Format.count(n, "photo"))") { _ = try $0.acceptSuggestedDates(assetIds: ids) }
    }

    private func dismiss(_ ids: [Int64]) {
        change(ids, "Took the suggested date off \(Format.count(ids.count, "photo")); the date stays unknown") { try $0.dismissSuggestedDates(assetIds: ids) }
    }

    private func forget(_ ids: [Int64]) {
        change(ids, "\(Format.count(ids.count, "photo")) now \(ids.count == 1 ? "has" : "have") an unknown date") { try $0.forgetReadDates(assetIds: ids) }
    }

    /// Makes a change that the banner's Undo can take back.
    private func change(_ ids: [Int64], _ text: String, _ apply: (Library) throws -> Void) {
        guard let library = model.library, !ids.isEmpty else { return }
        do {
            let before = try library.dateSnapshot(assetIds: ids)
            try apply(library)
            lastChange = Change(before: before, text: text)
            selection.subtract(ids)
            model.photosChanged()
        } catch {
            model.message = "The dates couldn't be changed: \(error.localizedDescription)"
        }
    }

    private func undo(_ change: Change) {
        guard let library = model.library else { return }
        try? library.restoreDates(change.before)
        lastChange = nil
        model.photosChanged()
    }

    private func load() async {
        guard let library = model.library else { return }
        let tab = tab
        let result = await Task.detached(priority: .userInitiated) { () -> ([Asset], (unknown: Int, printed: Int, saved: Int)) in
            let scope: AssetScope = switch tab {
            case .unknown: .noDate
            case .printed: .dated(.imprint)
            case .saved: .dated(.saved)
            }
            let list = (try? library.assets(in: scope)) ?? []
            return (list, (try? library.datesToCheck()) ?? (0, 0, 0))
        }.value
        guard tab == self.tab else { return }
        counts = result.1
        groups = Self.group(result.0, tab: tab)
        assets = groups.flatMap(\.assets)
        selection.formIntersection(Set(assets.compactMap(\.id)))
        loaded = true
    }

    /// Unknown dates by what they suggest, newest first, then the ones with no suggestion.
    /// Dates read from pictures by month.
    static func group(_ assets: [Asset], tab: Tab) -> [DateGroup] {
        struct Bucket { var key: String; var sort: Double; var title: String; var assets: [Asset] = [] }
        var buckets: [String: Bucket] = [:]
        for asset in assets {
            let key: String, sort: Double, title: String
            if tab == .unknown {
                if let time = asset.suggestedTakenAt, let source = asset.suggestedDateSource {
                    let c = WallClock.components(time)
                    if source == .folder {
                        key = "folder-\(c.year)"
                        title = "\(c.year), from folder names"
                    } else {
                        key = "\(c.year)-\(c.month)"
                        title = Format.month(time)
                    }
                    sort = time
                } else {
                    key = "none"; sort = -.infinity; title = "Nothing Suggested"
                }
            } else if let time = asset.takenAt {
                let c = WallClock.components(time)
                key = "\(c.year)-\(c.month)"; sort = time; title = Format.month(time)
            } else {
                key = "none"; sort = -.infinity; title = "Date unknown"
            }
            buckets[key, default: Bucket(key: key, sort: sort, title: title)].assets.append(asset)
        }
        return buckets.values.sorted { $0.sort > $1.sort }.map { bucket in
            let list = bucket.assets.sorted { ($0.suggestedTakenAt ?? $0.takenAt ?? 0) > ($1.suggestedTakenAt ?? $1.takenAt ?? 0) }
            let suggested = tab == .unknown && list.allSatisfy { $0.suggestedTakenAt != nil }
            var detail = Format.count(list.count, list.contains { $0.mediaType == .video } ? "item" : "photo")
            if suggested {
                let sources = Set(list.compactMap(\.suggestedDateSource))
                detail += " · " + (sources.count == 1 ? Format.clueOrigin(sources.first!) : "suggested by file names, folders and file dates")
            } else if tab == .unknown {
                detail += " · no date suggested"
            }
            return DateGroup(id: bucket.key, title: bucket.title, detail: detail, assets: list, suggested: suggested)
        }
    }
}
