import AppKit
import KeepsakeCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case photos, favorites, videos, search, people, places, lookalikes, folders, undated, hidden
    case person(Int64)
}

/// Everything the windows share: the open library, the background worker, and what's selected.
@MainActor
@Observable
final class AppModel {
    /// One model for the whole app: the windows and the menu bar item both use it.
    static let shared = AppModel()

    var library: Library?
    /// Set when the saved library can't be opened (for example its drive isn't connected).
    var libraryProblem: String?
    var needsWelcome = false
    var status = Pipeline.Status()
    /// Bumps when photos change, so open views know to reload.
    var contentVersion = 0
    /// Bumps when names or face groups change.
    var peopleVersion = 0
    var selection: SidebarItem? = .photos
    var searchText = ""
    var activeSearch = ""
    var faceModelsMissing = false
    var stats = LibraryStats()
    var people: [PersonSummary] = []
    var accounts: [SourceAccount] = []
    var message: String?
    /// Set by the `-startScreen viewer` launch option: open the first photo with several faces.
    var openFirstGroupPhoto = false
    /// Set by `-startScreen cluster`: open the largest unnamed face group.
    var openFirstCluster = false
    /// Set by `-startScreen review:<name>`: open that person's To Confirm tab.
    var openReviewTab = false
    /// Set by `-startScreen faces:<name>`: open that person's All Faces tab.
    var openFacesTab = false

    @ObservationIgnored private var pipeline: Pipeline?
    @ObservationIgnored private var contentDirty = false
    @ObservationIgnored private var timer: Timer?

    static let libraryPathKey = "libraryPath"

    init() {
        if let path = UserDefaults.standard.string(forKey: Self.libraryPathKey) {
            open(URL(fileURLWithPath: path), creating: false)
        } else {
            needsWelcome = true
        }
        applyStartScreen()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushContentChanges() }
        }
    }

    /// `-startScreen people|folders|places|lookalikes|viewer|person:<name>|review:<name>|faces:<name>|search:<text>` opens straight to a screen.
    private func applyStartScreen() {
        guard let start = UserDefaults.standard.string(forKey: "startScreen") else { return }
        let parts = start.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "people": selection = .people
        case "folders": selection = .folders
        case "places": selection = .places
        case "lookalikes": selection = .lookalikes
        case "undated": selection = .undated
        case "viewer": openFirstGroupPhoto = true
        case "cluster": selection = .people; openFirstCluster = true
        case "review", "faces":
            if parts.count > 1, let library, let person = try? library.people().first(where: { $0.name.caseInsensitiveCompare(parts[1]) == .orderedSame }), let id = person.id {
                selection = .person(id)
                if parts[0] == "review" { openReviewTab = true } else { openFacesTab = true }
            }
        case "search": if parts.count > 1 { runSearch(parts[1]) }
        case "person":
            if parts.count > 1, let library, let person = try? library.people().first(where: { $0.name.caseInsensitiveCompare(parts[1]) == .orderedSame }), let id = person.id {
                selection = .person(id)
            }
        default: break
        }
    }

    // MARK: Library

    var libraryRoot: URL {
        UserDefaults.standard.string(forKey: Self.libraryPathKey).map { URL(fileURLWithPath: $0) } ?? Library.defaultRoot
    }

    /// Opens (or creates) the library folder and starts background work.
    func open(_ root: URL, creating: Bool) {
        pipeline?.stop()
        pipeline = nil
        library = nil
        libraryProblem = nil
        let databaseExists = FileManager.default.fileExists(atPath: root.appendingPathComponent("Database/keepsake.sqlite").path)
        if !creating && !databaseExists {
            // Never quietly start an empty library where a full one is expected.
            libraryProblem = "Your library wasn't found at \(root.path). If it lives on an external drive, connect the drive and try again."
            return
        }
        do {
            let library = try Library(root: root)
            UserDefaults.standard.set(root.path, forKey: Self.libraryPathKey)
            self.library = library
            needsWelcome = false
            refreshSummaries()
            startPipeline(library)
        } catch {
            libraryProblem = "The library at \(root.path) couldn't be opened: \(error.localizedDescription)"
        }
    }

    private func startPipeline(_ library: Library) {
        Task.detached(priority: .userInitiated) {
            // Loading the face models takes a moment; keep it off the main thread.
            let engine = FaceEngine.locateModels().flatMap { try? FaceEngine(modelsDirectory: $0) }
            let pipeline = Pipeline(library: library, faceEngine: engine)
            pipeline.readsApplePhotos = true
            pipeline.onStatus = { [weak self] status in
                Task { @MainActor in self?.status = status }
            }
            pipeline.onContentChanged = { [weak self] in
                Task { @MainActor in self?.contentDirty = true }
            }
            await MainActor.run {
                guard self.library === library else { return }
                self.faceModelsMissing = engine == nil
                self.pipeline = pipeline
                pipeline.start()
            }
        }
    }

    private func flushContentChanges() {
        guard contentDirty else { return }
        contentDirty = false
        contentVersion += 1
        peopleVersion += 1
        refreshSummaries()
    }

    func refreshSummaries() {
        guard let library else { return }
        Task.detached(priority: .utility) {
            let stats = (try? library.stats()) ?? LibraryStats()
            let people = (try? PeopleStore(library: library).summaries()) ?? []
            let accounts = (try? library.sourceAccounts()) ?? []
            await MainActor.run {
                guard self.library === library else { return }
                self.stats = stats
                self.people = people
                self.accounts = accounts
            }
        }
    }

    // MARK: Background work

    func togglePaused() {
        guard let pipeline else { return }
        let paused = !pipeline.isPaused
        pipeline.setPaused(paused)
        status.isPaused = paused
        if paused { status.phase = .paused }
    }

    func rescan() { pipeline?.requestScan() }

    func settingsChanged() { pipeline?.settingsChanged() }

    /// Call after naming, confirming or rejecting faces.
    func peopleChanged() {
        peopleVersion += 1
        pipeline?.requestPeopleRefresh()
        refreshSummaries()
    }

    /// Call after setting faces aside. Nobody's recognition changes, so there is nothing to
    /// regroup (which takes minutes on a big library); the lists just drop those faces.
    func facesSetAside() {
        peopleVersion += 1
        refreshSummaries()
    }

    func photosChanged() {
        contentVersion += 1
        refreshSummaries()
    }

    func tidy() { pipeline?.requestTidy() }

    // MARK: Folders

    func pickFolders(startingAt directory: URL? = nil) {
        let panel = NSOpenPanel()
        if let directory { panel.directoryURL = directory }
        panel.title = "Choose folders that hold photos"
        panel.message = "Keepsake copies what it finds into your library. The folders themselves are never changed."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true   // an Apple Photos library is a package, which counts as a file
        panel.allowedContentTypes = [.folder, UTType("com.apple.photos.library") ?? .package]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addFolders(panel.urls) }
    }

    func addFolders(_ urls: [URL]) {
        guard let library else { return }
        let scanner = Scanner(library: library)
        var problems: [String] = []
        for url in urls {
            do { try scanner.addSource(path: url.path) } catch { problems.append(error.localizedDescription) }
        }
        message = problems.isEmpty ? nil : problems.joined(separator: "\n")
        selection = .folders
        refreshSummaries()
        pipeline?.requestScan()
    }

    /// Adds the Photos app's library, iCloud Photos included. macOS asks permission the first time it is read.
    func addApplePhotos() {
        guard let library else { return }
        do { try Scanner(library: library).addApplePhotos() } catch { message = error.localizedDescription }
        selection = .folders
        refreshSummaries()
        pipeline?.requestScan()
    }

    /// A folder Keepsake reads is now somewhere else (a cloud app changed where it keeps its files,
    /// or a disk was renamed). Asks where, and points Keepsake there. Nothing on disk is touched.
    func moveSource(_ source: Source) {
        guard let library, let id = source.id else { return }
        let panel = NSOpenPanel()
        panel.title = "Where is “\(source.name)” now?"
        panel.message = "Choose the folder that now holds the same photos. Keepsake only changes where it looks: nothing is moved, copied or deleted."
        panel.prompt = "Use This Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scanner = Scanner(library: library)
        do {
            let check = try scanner.checkMove(id: id, to: url.path)
            if check.present > 0 && !check.allPresent {
                let alert = NSAlert()
                alert.messageText = "Only \(Format.count(check.present, "photo")) of the \(check.known.formatted()) Keepsake knows from “\(source.name)” are in that folder."
                alert.informativeText = "If a cloud app is still filling the folder in, wait until it has finished and try again. If you use it now, the rest will be listed as no longer in the folder."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Use It Anyway")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            try scanner.moveSource(id: id, to: url.path)
            message = nil
        } catch {
            message = error.localizedDescription
        }
        refreshSummaries()
        pipeline?.requestScan()
    }

    func removeSource(_ source: Source) {
        guard let library, let id = source.id else { return }
        try? library.removeSource(id: id)
        refreshSummaries()
    }

    // MARK: Where originals are kept

    /// Asks for a folder (in a cloud drive or on another disk) to hold the originals from now on.
    func chooseOriginalsLocation() {
        guard let library else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose where to keep the originals"
        panel.message = "Pick a folder in a cloud drive (Google Drive, iCloud Drive, OneDrive…) or on another disk. Keepsake makes a “Keepsake Originals” folder inside it."
        panel.prompt = "Keep Originals Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let target = chosen.lastPathComponent == "Keepsake Originals" ? chosen : chosen.appendingPathComponent("Keepsake Originals", isDirectory: true)
        do {
            try library.setOriginalsLocation(target)
            pipeline?.requestTidy()
        } catch {
            message = "That folder can't be used: \(error.localizedDescription)"
        }
    }

    /// Puts originals back inside the library folder.
    func keepOriginalsInLibrary() {
        try? library?.setOriginalsLocation(nil)
        pipeline?.requestTidy()
    }

    // MARK: Search

    func runSearch(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchText = trimmed
        activeSearch = trimmed
        selection = .search
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                message = "Couldn't change the login setting: \(error.localizedDescription)"
            }
        }
    }
}
