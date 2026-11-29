import KeepsakeCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Library", systemImage: "photo.stack") }
            BackgroundSettings().tabItem { Label("Background", systemImage: "gearshape.2") }
            PlaceSettings().tabItem { Label("Places", systemImage: "map") }
            HealthSettings().tabItem { Label("Health", systemImage: "checkmark.shield") }
        }
        .frame(width: 600, height: 560)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = false
    @State private var release = true
    @State private var limitGB = 0.0
    @State private var originals = OriginalsStore.Summary(location: Library.defaultRoot)

    private func saveLimit() {
        model.library?.setSetting("originalsLimitGB", limitGB > 0 ? String(limitGB) : nil)
        model.tidy()
    }

    private func refreshOriginals() {
        guard let library = model.library else { return }
        release = library.boolSetting("releaseOriginals", default: true)
        limitGB = Double(library.setting("originalsLimitGB") ?? "") ?? 0
        Task.detached {
            let summary = OriginalsStore.summary(library: library)
            await MainActor.run { originals = summary }
        }
    }

    var body: some View {
        Form {
            Section("Library location") {
                LabeledContent("Folder") {
                    Text(model.libraryRoot.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                if let library = model.library {
                    LabeledContent("Contains", value: "\(model.stats.total.formatted()) photos and videos · \(Format.bytes(model.stats.bytes))")
                    LabeledContent("Free space on its disk", value: Format.bytes(library.freeSpace()))
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.open(model.libraryRoot) }
                    Button("Open a Different Library…") { chooseLibrary() }
                }
                Text("To move the library to a bigger drive: quit Keepsake, move the “Keepsake Library” folder in Finder, then open it here from its new place. Everything inside refers to itself, so nothing breaks.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Where the originals are kept") {
                LabeledContent("Folder") {
                    Text(originals.location.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                if originals.waitingToMove > 0 {
                    LabeledContent("Still moving over", value: "\(originals.waitingToMove.formatted()) originals")
                }
                if model.library?.originalsMoved == true {
                    LabeledContent("Use at most") {
                        HStack {
                            TextField("no limit", value: $limitGB, format: .number)
                                .frame(width: 70)
                                .multilineTextAlignment(.trailing)
                                .onSubmit { saveLimit() }
                            Text("GB there (0 = no limit)")
                        }
                    }
                    .help("Cloud storage is usually shared with other things. A full Google account stops Gmail. Keepsake stops moving originals when it reaches this.")
                }
                if originals.inCloud {
                    LabeledContent("On this Mac / online-only", value: "\(originals.onThisMac.formatted()) / \(originals.onlineOnly.formatted())")
                    Toggle("Free up this Mac's copy once a photo is safely uploaded", isOn: $release)
                        .onChange(of: release) { _, value in
                            model.library?.setSetting("releaseOriginals", value ? "1" : "0")
                            model.tidy()
                        }
                }
                HStack {
                    Button("Keep Originals in a Cloud Drive or Another Folder…") { model.chooseOriginalsLocation(); refreshOriginals() }
                    if model.library?.originalsMoved == true {
                        Button("Keep Them in the Library Again") { model.keepOriginalsInLibrary(); refreshOriginals() }
                    }
                }
                Text("The photos themselves don't have to fit on this Mac. Put the originals in a cloud drive and Keepsake moves them there a few at a time: each is copied and checked, the drive uploads it, and then this Mac's copy is released. Previews, faces and search stay here, so browsing is still instant; a full-size photo downloads when you open it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Running") {
                Toggle("Open Keepsake when I log in", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        if value != model.launchAtLogin { model.launchAtLogin = value }
                    }
                Text("Keepsake keeps working from the menu bar after its window is closed, and picks up where it left off after a restart.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = model.launchAtLogin
            refreshOriginals()
        }
        .onChange(of: model.contentVersion) { refreshOriginals() }
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Keepsake Library folder, or a folder to create one in"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isLibrary = FileManager.default.fileExists(atPath: url.appendingPathComponent("Database/keepsake.sqlite").path)
        model.open(isLibrary ? url : url.appendingPathComponent("Keepsake Library", isDirectory: true), creating: !isLibrary)
    }
}

private struct BackgroundSettings: View {
    @Environment(AppModel.self) private var model
    @State private var pauseOnBattery = true
    @State private var workers = 0
    @State private var reserveGB = 10.0
    @State private var evict = true

    var body: some View {
        Form {
            Section("Pace") {
                Picker("Speed", selection: $workers) {
                    Text("Gentle — barely noticeable").tag(1)
                    Text("Balanced").tag(0)
                    Text("Fast — use most of the Mac").tag(max(2, ProcessInfo.processInfo.activeProcessorCount - 1))
                }
                Toggle("Wait for power before analyzing photos", isOn: $pauseOnBattery)
                    .accessibilityIdentifier("settings.pauseOnBattery")
            }
            Section("Disk space") {
                LabeledContent("Always leave free") {
                    Stepper("\(Int(reserveGB)) GB", value: $reserveGB, in: 1...200, step: 1)
                }
                Toggle("Hand cloud files back after importing them", isOn: $evict)
                    .accessibilityIdentifier("settings.evict")
                Text("Photos that were online-only (OneDrive, Google Drive) have to be downloaded to be imported. With this on, each one is returned to online-only once its copy is safely in the library, so importing doesn't fill the disk twice.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: read)
        .onChange(of: pauseOnBattery) { write() }
        .onChange(of: workers) { write() }
        .onChange(of: reserveGB) { write() }
        .onChange(of: evict) { write() }
    }

    private func read() {
        guard let library = model.library else { return }
        pauseOnBattery = library.boolSetting("pauseOnBattery", default: true)
        workers = Int(library.setting("workers") ?? "") ?? 0
        reserveGB = Double(library.setting("reserveGB") ?? "") ?? 10
        evict = library.boolSetting("evictAfterImport", default: true)
    }

    private func write() {
        guard let library = model.library else { return }
        library.setSetting("pauseOnBattery", pauseOnBattery ? "1" : "0")
        library.setSetting("workers", String(workers))
        library.setSetting("reserveGB", String(Int(reserveGB)))
        library.setSetting("evictAfterImport", evict ? "1" : "0")
        model.settingsChanged()
    }
}

private struct PlaceSettings: View {
    @Environment(AppModel.self) private var model
    @State private var useApple = false
    @State private var places: [UserPlace] = []

    var body: some View {
        Form {
            Section("Place names") {
                Toggle("Look up detailed place names with Apple Maps", isOn: $useApple)
                    .onChange(of: useApple) { _, value in
                        model.library?.setSetting("useAppleGeocoder", value ? "1" : "0")
                        model.tidy()
                    }
                Text("Off: towns, states, countries and well-known landmarks are worked out on this Mac with nothing sent anywhere. On: Keepsake also asks Apple for the name of each spot (“Ko Olina Beach Park”), which sends the coordinates of your photos — never the photos — to Apple. It runs slowly in the background, about 40 places a minute.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Places you named") {
                if places.isEmpty {
                    Text("Open a photo with a location and choose “Name This Place” to give a spot your own name, like “Grandma's house”.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(places) { place in
                    HStack {
                        Text(place.name)
                        Spacer()
                        Text("within \(Int(place.radiusMeters)) m").foregroundStyle(.secondary)
                        Button(role: .destructive) {
                            try? model.library?.deleteUserPlace(place)
                            load()
                        } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            useApple = model.library?.boolSetting("useAppleGeocoder", default: false) ?? false
            load()
        }
    }

    private func load() { places = (try? model.library?.userPlaces()) ?? [] }
}

private struct HealthSettings: View {
    @Environment(AppModel.self) private var model
    @State private var verifying = false
    @State private var progress = 0.0
    @State private var result: String?
    @State private var cancel = false

    var body: some View {
        Form {
            Section("Check the library") {
                Text("Re-reads every photo in the library and compares it with the fingerprint taken when it was imported. Any file that has been damaged, changed or lost is reported.")
                    .font(.callout).foregroundStyle(.secondary)
                if verifying {
                    ProgressView(value: progress)
                    Button("Stop") { cancel = true }
                } else {
                    Button("Check Every File Now") { verify() }
                        .accessibilityIdentifier("settings.verify")
                }
                if let result { Text(result).fixedSize(horizontal: false, vertical: true) }
            }
            Section("Rebuild") {
                Button("Regroup Unnamed Faces") { model.peopleChanged() }
                Button("Look for Look-alikes Again") { model.tidy() }
                Button("Rebuild the Search Index") {
                    guard let library = model.library else { return }
                    Task.detached { try? SearchIndexer.reindexAll(library) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func verify() {
        guard let library = model.library else { return }
        verifying = true
        cancel = false
        result = nil
        progress = 0
        Task.detached(priority: .utility) {
            let failed = (try? library.verifyOriginals(progress: { done, total in
                let fraction = total > 0 ? Double(done) / Double(total) : 0
                var stop = false
                DispatchQueue.main.sync {
                    progress = fraction
                    stop = cancel
                }
                return !stop
            })) ?? []
            await MainActor.run {
                verifying = false
                if cancel {
                    result = "Stopped."
                } else if failed.isEmpty {
                    result = "✓ Every file in the library matches its fingerprint."
                } else {
                    result = "⚠️ \(failed.count) files don't match or are missing:\n" + failed.prefix(8).map(\.relPath).joined(separator: "\n")
                }
            }
        }
    }
}
