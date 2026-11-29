import AVKit
import KeepsakeCore
import MapKit
import SwiftUI

struct FaceEntry: Identifiable {
    var face: Face
    var person: Person?
    var suggestion: Person?
    var id: Int64 { face.id ?? 0 }
}

/// One photo, full size, with its faces and everything known about it.
struct PhotoViewer: View {
    @Environment(AppModel.self) private var model
    let assets: [Asset]
    let index: Int
    let onMove: (Int) -> Void
    let onClose: () -> Void

    @State private var asset: Asset?
    @State private var image: NSImage?
    @State private var faces: [FaceEntry] = []
    @State private var labels: [String] = []
    @State private var sourcePaths: [String] = []
    @State private var player: AVPlayer?
    @State private var namingFace: Int64?
    @AppStorage("showFaceBoxes") private var showFaces = true
    @AppStorage("showInfoPanel") private var showInfo = true
    @FocusState private var focused: Bool

    private var current: Asset { asset ?? assets[index] }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color.black
                if current.mediaType == .video, let player {
                    VideoPlayer(player: player)
                } else if let image {
                    GeometryReader { geo in
                        let fitted = fit(image.size, in: geo.size)
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: image)
                                .resizable()
                                .frame(width: fitted.width, height: fitted.height)
                                .position(x: fitted.midX, y: fitted.midY)
                            if showFaces {
                                ForEach(faces.filter { !$0.face.isTagOnly }) { entry in
                                    faceBox(entry, in: fitted)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .overlay(alignment: .top) { controls }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }

            if showInfo {
                Divider()
                InfoPanel(asset: current, faces: faces, labels: labels, sourcePaths: sourcePaths, onChanged: reload) { faceId in
                    showFaces = true   // the naming panel opens from the face's box in the photo
                    namingFace = faceId
                }
                    .frame(width: 310)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onAppear { focused = true }
        .task(id: "\(assets[index].id ?? 0)-\(model.peopleVersion)") { await load() }
        .onChange(of: assets[index].id) { image = nil; player?.pause(); player = nil }
        .onDisappear { player?.pause() }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { onClose() } label: { Label("Back", systemImage: "chevron.left") }
                .accessibilityIdentifier("viewer.back")
            Spacer()
            Text("\(index + 1) of \(assets.count)").foregroundStyle(.white.opacity(0.8)).monospacedDigit()
            Button { move(-1) } label: { Image(systemName: "arrow.left") }.disabled(index == 0)
            Button { move(1) } label: { Image(systemName: "arrow.right") }.disabled(index >= assets.count - 1)
            Button { toggleFavorite() } label: { Image(systemName: current.favorite ? "heart.fill" : "heart") }
                .help("Favorite")
                .accessibilityIdentifier("viewer.favorite")
            Toggle(isOn: $showFaces) { Image(systemName: "person.crop.square") }
                .toggleStyle(.button)
                .help("Show face boxes")
            Toggle(isOn: $showInfo) { Image(systemName: "info.circle") }
                .toggleStyle(.button)
                .help("Show details")
        }
        .buttonStyle(.bordered)
        .padding(10)
        .background(.black.opacity(0.35))
        .environment(\.colorScheme, .dark)
    }

    private func fit(_ imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale, h = imageSize.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }

    @ViewBuilder
    private func faceBox(_ entry: FaceEntry, in fitted: CGRect) -> some View {
        let rect = CGRect(x: fitted.minX + entry.face.x * fitted.width, y: fitted.minY + entry.face.y * fitted.height,
                          width: entry.face.w * fitted.width, height: entry.face.h * fitted.height)
        let named = entry.person != nil
        let label = entry.person?.name ?? entry.suggestion.map { "\($0.name)?" } ?? (entry.face.ignored ? "" : "Who is this?")
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(named ? Color.white : Color.yellow, style: StrokeStyle(lineWidth: 1.5, dash: named ? [] : [5, 3]))
                .shadow(color: .black.opacity(0.6), radius: 2)
                .opacity(entry.face.ignored ? 0.35 : 1)
            if !label.isEmpty {
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(named ? Color.black.opacity(0.65) : Color.yellow.opacity(0.9), in: Capsule())
                    .foregroundStyle(named ? .white : .black)
                    .offset(y: 22)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .contentShape(Rectangle())
        .onTapGesture { namingFace = entry.id }
        .accessibilityElement()
        .accessibilityLabel(entry.person.map { "Face: \($0.name)" } ?? entry.suggestion.map { "Face: possibly \($0.name)" } ?? "Face: not named")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(named ? "face.named" : "face.unnamed")
        .accessibilityAction { namingFace = entry.id }
        .popover(isPresented: Binding(get: { namingFace == entry.id }, set: { if !$0 { namingFace = nil; focused = true } })) {
            FaceNamer(entry: entry) {
                namingFace = nil
                focused = true
                model.peopleChanged()
            }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    private func move(_ delta: Int) {
        let next = index + delta
        guard assets.indices.contains(next) else { return }
        onMove(next)
    }

    private func toggleFavorite() {
        guard let library = model.library, let id = current.id else { return }
        try? library.setFavorite(assetId: id, !current.favorite)
        reload()
        model.photosChanged()
    }

    private func reload() {
        Task { await load() }
    }

    private func load() async {
        guard let library = model.library, let id = assets[index].id else { return }
        let base = assets[index]
        let loaded = await Task.detached(priority: .userInitiated) { () -> (Asset?, [FaceEntry], [String], [String]) in
            let asset = try? library.asset(id: id)
            let faces = ((try? library.faces(inAsset: id)) ?? []).map { FaceEntry(face: $0.face, person: $0.person, suggestion: $0.suggestion) }
            return (asset, faces, (try? library.labels(forAsset: id)) ?? [], (try? library.sourcePaths(forAsset: id)) ?? [])
        }.value
        guard assets.indices.contains(index), assets[index].id == id else { return }
        asset = loaded.0 ?? base
        faces = loaded.1
        labels = loaded.2
        sourcePaths = loaded.3

        let url = library.url(for: base)
        if base.mediaType == .video {
            if player == nil { player = AVPlayer(url: url) }
        } else if image == nil {
            let decoded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let cg = ImageLoader.loadImage(url: url, maxPixel: 3000) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            if assets.indices.contains(index), assets[index].id == id { image = decoded }
            // Opening an online-only original brought it back to this Mac; note that so it is released again later.
            if base.released, decoded != nil { OriginalsStore.markLocal(library: library, assetId: id) }
        }
    }
}

// MARK: - Naming a face

/// The little panel that appears when a face is clicked: say who it is.
struct FaceNamer: View {
    @Environment(AppModel.self) private var model
    let entry: FaceEntry
    let onDone: () -> Void

    @State private var name = ""
    @FocusState private var typing: Bool

    private var matches: [PersonSummary] {
        let typed = name.trimmingCharacters(in: .whitespaces).lowercased()
        let people = model.people.filter { $0.id != entry.person?.id }
        if typed.isEmpty { return Array(people.prefix(6)) }
        return Array(people.filter { $0.person.name.lowercased().contains(typed) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                FaceChip(faceId: entry.id, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    if let person = entry.person {
                        Text(person.name).font(.headline)
                        Text(entry.face.assignSource == .auto ? "Recognized automatically" : "Named by you")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Who is this?").font(.headline)
                    }
                }
            }

            if entry.person == nil, let suggestion = entry.suggestion {
                HStack {
                    Button("Yes, it's \(suggestion.name)") { assign(to: suggestion.id) }
                        .buttonStyle(.borderedProminent)
                    Button("No") { reject(suggestion.id) }
                }
            }

            TextField(entry.person == nil ? "Type a name" : "Change to…", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit { commitTyped() }
                .accessibilityIdentifier("faceNamer.name")

            ForEach(matches) { summary in
                Button { assign(to: summary.id) } label: {
                    HStack(spacing: 8) {
                        FaceChip(faceId: summary.coverFaceId, size: 24)
                        Text(summary.person.name)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            let typed = name.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, !model.people.contains(where: { $0.person.name.caseInsensitiveCompare(typed) == .orderedSame }) {
                Button { commitTyped() } label: { Label("Add “\(typed)” as a new person", systemImage: "plus.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }

            Divider()
            HStack {
                if let person = entry.person {
                    Button("This isn't \(person.name)") { reject(person.id) }
                } else {
                    Button(entry.face.ignored ? "Track This Face Again" : "Not Someone I Know") { toggleIgnored() }
                }
            }
            .buttonStyle(.link)
        }
        .padding(14)
        .frame(width: 270)
        .onAppear { typing = true }
    }

    private func commitTyped() {
        let typed = name.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, let library = model.library else { return }
        guard let person = try? PeopleStore(library: library).person(named: typed) else { return }
        assign(to: person.id)
    }

    private func assign(to personId: Int64?) {
        guard let library = model.library, let personId else { return }
        try? PeopleStore(library: library).assign(faceIds: [entry.id], to: personId, source: .manual)
        onDone()
    }

    private func reject(_ personId: Int64?) {
        guard let library = model.library, let personId else { return }
        try? PeopleStore(library: library).reject(faceIds: [entry.id], personId: personId)
        onDone()
    }

    private func toggleIgnored() {
        guard let library = model.library else { return }
        try? PeopleStore(library: library).setIgnored(faceIds: [entry.id], !entry.face.ignored)
        onDone()
    }
}

// MARK: - Details

struct InfoPanel: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    let faces: [FaceEntry]
    let labels: [String]
    let sourcePaths: [String]
    let onChanged: () -> Void
    /// Opens the naming panel on that face in the photo.
    let onNameFace: (Int64) -> Void

    @State private var note = ""
    @State private var namingPlace = false
    @State private var placeName = ""
    @State private var placeRadius = 100.0
    @State private var myPlaces: [String] = []
    @State private var changingDate = false
    @State private var newDate = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section("When", icon: "calendar") {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Format.when(asset)).foregroundStyle(asset.takenAt == nil ? .secondary : .primary)
                        Spacer()
                        Button(asset.takenAt == nil ? "Set Date…" : "Change…") {
                            let time = asset.takenAt ?? asset.suggestedTakenAt ?? WallClock.from(instant: Date())
                            newDate = Date(timeIntervalSince1970: time - Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: time))))
                            changingDate = true
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("info.changeDate")
                        .popover(isPresented: $changingDate) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("When was this taken?").font(.headline)
                                DatePicker("", selection: $newDate).labelsHidden().datePickerStyle(.field)
                                Text("Only Keepsake's record changes; the file is left exactly as it is.").font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Spacer()
                                    Button("Save") { saveDate() }.buttonStyle(.borderedProminent)
                                        .accessibilityIdentifier("info.saveDate")
                                }
                            }
                            .padding(14)
                            .frame(width: 290)
                        }
                    }
                    if asset.takenAt == nil, let suggested = asset.suggestedTakenAt, let clue = asset.suggestedDateSource {
                        // A date from outside the photo itself is only offered, never assumed.
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(Format.clueSentence(clue)) \(Format.clueDate(suggested, clue)).")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Button("Use This Date") { useSuggestedDate() }
                                    .accessibilityIdentifier("info.useSuggestedDate")
                                Button("Not That Date") { dismissSuggestedDate() }
                                    .accessibilityIdentifier("info.dismissSuggestedDate")
                            }
                            .controlSize(.small)
                        }
                    }
                    if let source = asset.takenAtSource, let note = dateNote(source) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(note).font(.caption).foregroundStyle(source == .saved || !source.isReliable ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if source == .imprint || source == .saved {
                                Button("Not That Date") { forgetReadDate() }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                    .accessibilityIdentifier("info.forgetDate")
                            }
                        }
                    }
                }

                section("Where", icon: "mappin.and.ellipse") {
                    if let place = asset.placeSummary {
                        Text(place)
                        if asset.geoSource == "inferred" {
                            Text("Estimated from photos taken at the same time").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No location saved in this photo").foregroundStyle(.secondary)
                    }
                    if let lat = asset.latitude, let lon = asset.longitude {
                        Map(initialPosition: .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                                                        span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02))),
                            interactionModes: []) {
                            Marker("", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
                        }
                        .frame(height: 130)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .id(asset.id)
                        if !myPlaces.isEmpty {
                            Label(myPlaces.joined(separator: ", "), systemImage: "star.fill").font(.callout)
                        }
                        Button("Name This Place…") { placeName = ""; namingPlace = true }
                            .buttonStyle(.link)
                            .popover(isPresented: $namingPlace) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Give this spot your own name").font(.headline)
                                    TextField("Grandma's house, the lake cabin…", text: $placeName)
                                        .textFieldStyle(.roundedBorder)
                                        .onSubmit { savePlace(lat, lon) }
                                    Picker("Covers", selection: $placeRadius) {
                                        Text("Just this spot (100 m)").tag(100.0)
                                        Text("The neighborhood (500 m)").tag(500.0)
                                        Text("The whole area (3 km)").tag(3000.0)
                                    }
                                    Text("Every photo taken there becomes findable by that name.").font(.caption).foregroundStyle(.secondary)
                                    HStack {
                                        Spacer()
                                        Button("Save") { savePlace(lat, lon) }
                                            .buttonStyle(.borderedProminent)
                                            .disabled(placeName.trimmingCharacters(in: .whitespaces).isEmpty)
                                    }
                                }
                                .padding(14)
                                .frame(width: 300)
                            }
                    }
                }

                section("Who", icon: "person.2") {
                    let named = faces.filter { $0.person != nil }
                    let unnamed = faces.filter { $0.person == nil && !$0.face.ignored }
                    if faces.isEmpty { Text("No faces found").foregroundStyle(.secondary) }
                    ForEach(named) { entry in
                        HStack(spacing: 8) {
                            Button {
                                if let id = entry.person?.id { model.selection = .person(id) }
                            } label: {
                                HStack(spacing: 8) {
                                    FaceChip(faceId: entry.face.isTagOnly ? nil : entry.id, size: 28)
                                    Text(entry.person?.name ?? "")
                                    if let age = Format.age(birth: entry.person?.birthTime, at: asset.takenAt) {
                                        Text("age \(age)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer(minLength: 0)
                            if entry.face.isTagOnly {
                                Button { removeTag(entry.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless)
                                    .help("Remove this tag")
                            } else if let person = entry.person {
                                Menu {
                                    Button("This Isn't \(person.name)") { reject(entry.id, from: person.id) }
                                    Button("It's Someone Else…") { onNameFace(entry.id) }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("Wrong person? Take the name off, or say who it really is")
                                .accessibilityIdentifier("who.change")
                            }
                        }
                    }
                    let absent = model.people.filter { summary in !named.contains { $0.person?.id == summary.id } }
                    if !absent.isEmpty {
                        Menu("Add Someone Who's Here…") {
                            ForEach(absent) { summary in
                                Button(summary.person.name) { tag(summary.id) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("For someone in the photo whose face wasn't picked up — turned away, far off, or hidden")
                    }
                    if !unnamed.isEmpty {
                        Text("\(Format.count(unnamed.count, "face")) not named yet — click a face in the photo to name it")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if !labels.isEmpty {
                    section("What", icon: "tag") {
                        FlowLayout(spacing: 5) {
                            ForEach(labels, id: \.self) { label in
                                Button(label.replacingOccurrences(of: "_", with: " ")) { model.runSearch(label.replacingOccurrences(of: "_", with: " ")) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                }

                section("Note", icon: "note.text") {
                    TextField("Add a note (searchable)", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .onSubmit { saveNote() }
                        .accessibilityIdentifier("info.note")
                }

                section("File", icon: "doc") {
                    Text(asset.originalName).textSelection(.enabled)
                    Text(fileLine).font(.caption).foregroundStyle(.secondary)
                    if asset.released {
                        Label("The original is kept online and downloads when opened", systemImage: "icloud")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let camera = [asset.cameraMake, asset.cameraModel].compactMap({ $0 }).joined(separator: " ").nilIfEmpty {
                        Text(camera).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Show in Library Folder") {
                        if let library = model.library { NSWorkspace.shared.activateFileViewerSelecting([library.url(for: asset)]) }
                    }
                    .buttonStyle(.link)
                }

                section(sourcePaths.count > 1 ? "Found in \(sourcePaths.count) places" : "Came from", icon: "folder") {
                    ForEach(sourcePaths, id: \.self) { path in
                        Button {
                            if ApplePhotos.isPhotosPath(path) {
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app"))
                            } else {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        } label: {
                            Text(displayPath(path)).font(.caption).multilineTextAlignment(.leading).lineLimit(3)
                        }
                        .buttonStyle(.link)
                        .help(path)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.background)
        .onChange(of: asset.id, initial: true) {
            note = asset.note ?? ""
            loadMyPlaces()
        }
    }

    private func saveDate() {
        guard let library = model.library, let id = asset.id else { return }
        try? library.setDate(assetId: id, takenAt: WallClock.from(instant: newDate))
        changingDate = false
        onChanged()
        model.photosChanged()
    }

    private func useSuggestedDate() {
        guard let library = model.library, let id = asset.id else { return }
        try? library.acceptSuggestedDates(assetIds: [id])
        onChanged()
        model.photosChanged()
    }

    private func dismissSuggestedDate() {
        guard let library = model.library, let id = asset.id else { return }
        try? library.dismissSuggestedDates(assetIds: [id])
        onChanged()
        model.photosChanged()
    }

    private func forgetReadDate() {
        guard let library = model.library, let id = asset.id else { return }
        try? library.forgetReadDates(assetIds: [id])
        onChanged()
        model.photosChanged()
    }

    private func tag(_ personId: Int64) {
        guard let library = model.library, let id = asset.id else { return }
        try? PeopleStore(library: library).tag(assetId: id, personId: personId)
        onChanged()
        model.refreshSummaries()
    }

    private func reject(_ faceId: Int64, from personId: Int64?) {
        guard let library = model.library, let personId else { return }
        try? PeopleStore(library: library).reject(faceIds: [faceId], personId: personId)
        onChanged()
        model.peopleChanged()
    }

    private func removeTag(_ faceId: Int64) {
        guard let library = model.library else { return }
        try? PeopleStore(library: library).removeTag(faceId: faceId)
        onChanged()
        model.refreshSummaries()
    }

    private func loadMyPlaces() {
        guard let library = model.library, let lat = asset.latitude, let lon = asset.longitude else { myPlaces = []; return }
        myPlaces = (try? library.userPlaceNames(latitude: lat, longitude: lon)) ?? []
    }

    private func savePlace(_ latitude: Double, _ longitude: Double) {
        let name = placeName.trimmingCharacters(in: .whitespaces)
        guard let library = model.library, !name.isEmpty else { return }
        try? library.addUserPlace(name: name, latitude: latitude, longitude: longitude, radiusMeters: placeRadius)
        namingPlace = false
        loadMyPlaces()
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }

    private var fileLine: String {
        var parts: [String] = []
        if let w = asset.width, let h = asset.height { parts.append("\(w) × \(h)") }
        parts.append(Format.bytes(asset.fileSize))
        if let duration = asset.duration { parts.append(Format.duration(duration)) }
        return parts.joined(separator: " · ")
    }

    private func dateNote(_ source: DateSource) -> String? {
        switch source {
        case .exif, .video: return nil
        case .filename: return "Date read from the file name"
        case .folder: return "Only the year is known, from the folder name"
        case .fileDate: return "Guessed from the file's date — may be when it was copied, not taken"
        case .sidecar: return "Date from the photo service's own record"
        case .imprint: return "Read from the date printed on the photo"
        case .saved: return "Only when the file was last saved is recorded — that may be when it was edited or scanned, not taken"
        case .manual:
            if let clue = asset.suggestedDateSource, asset.suggestedTakenAt == asset.takenAt {
                switch clue {
                case .folder: return "You used the year from the folder name"
                case .fileDate: return "You used the file's own date"
                default: return "You used the date from the file name"
                }
            }
            return "Date set by you"
        }
    }

    private func displayPath(_ path: String) -> String {
        if ApplePhotos.isPhotosPath(path) { return "Apple Photos · " + (path as NSString).lastPathComponent }
        return path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: "~/Library/CloudStorage/", with: "")
    }

    private func saveNote() {
        guard let library = model.library, let id = asset.id else { return }
        try? library.setNote(assetId: id, note)
        onChanged()
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Lays chips out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 300, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(width: bounds.width, subviews: subviews).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}
