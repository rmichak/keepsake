import KeepsakeCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.needsWelcome {
                WelcomeView()
            } else if let problem = model.libraryProblem {
                LibraryProblemView(problem: problem)
            } else if model.library != nil {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
                } detail: {
                    DetailView()
                }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search people, places, things, dates")
                .onSubmit(of: .search) { model.runSearch(model.searchText) }
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    for provider in providers {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
                            Task { @MainActor in model.addFolders([url]) }
                        }
                    }
                    return true
                }
            } else {
                ProgressView()
            }
        }
        .alert("Keepsake", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section("Library") {
                Label("Photos", systemImage: "photo.on.rectangle.angled")
                    .badge(model.stats.total - model.stats.hidden)
                    .tag(SidebarItem.photos)
                Label("Favorites", systemImage: "heart").tag(SidebarItem.favorites)
                if model.stats.videos > 0 {
                    Label("Videos", systemImage: "video").badge(model.stats.videos).tag(SidebarItem.videos)
                }
                Label("Places", systemImage: "map").tag(SidebarItem.places)
                if !model.activeSearch.isEmpty {
                    Label("Search Results", systemImage: "magnifyingglass").tag(SidebarItem.search)
                }
            }

            Section("People") {
                Label("All People", systemImage: "person.2")
                    .badge(model.stats.unnamedGroups > 0 ? Text("\(model.stats.unnamedGroups.formatted()) to name") : nil)
                    .tag(SidebarItem.people)
                ForEach(model.people.prefix(12)) { summary in
                    HStack(spacing: 8) {
                        FaceChip(faceId: summary.coverFaceId, size: 22)
                        Text(summary.person.name)
                        Spacer()
                        if summary.suggestionCount > 0 {
                            Text("\(summary.suggestionCount)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.orange.opacity(0.25), in: Capsule())
                                .help("\(summary.suggestionCount) faces to confirm")
                        }
                    }
                    .tag(SidebarItem.person(summary.id))
                }
            }

            Section("Organize") {
                Label("Folders", systemImage: "folder.badge.gearshape")
                    .badge(folderBadge)
                    .tag(SidebarItem.folders)
                Label("Look-alikes", systemImage: "square.on.square").tag(SidebarItem.lookalikes)
                Label("Dates to Check", systemImage: "calendar.badge.exclamationmark")
                    .badge(model.stats.undated > 0 ? Text("\(model.stats.undated.formatted()) unknown") : nil)
                    .tag(SidebarItem.undated)
                if model.stats.hidden > 0 {
                    Label("Hidden", systemImage: "eye.slash").badge(model.stats.hidden).tag(SidebarItem.hidden)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { StatusFooter() }
    }

    private var folderBadge: Text? {
        let problems = model.accounts.reduce(0) { $0 + $1.errors + $1.unavailable }
        return problems > 0 ? Text("\(problems.formatted()) not safe") : nil
    }
}

/// What the background worker is doing right now.
struct StatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 8) {
                if model.status.isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon).foregroundStyle(model.status.phase == .idle ? .green : .secondary)
                }
                Text(model.status.headline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    model.togglePaused()
                } label: {
                    Image(systemName: model.status.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderless)
                .help(model.status.isPaused ? "Resume background work" : "Pause background work")
            }
            if model.faceModelsMissing {
                Label("Face recognition models are missing. Run scripts/setup-models.sh and rebuild.", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private var icon: String {
        switch model.status.phase {
        case .idle: return "checkmark.circle.fill"
        case .paused: return "pause.circle"
        case .waiting: return "hourglass"
        default: return "circle"
        }
    }
}

// MARK: - Detail

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.selection ?? .photos {
        case .photos:
            PhotoBrowser(scope: .all, title: "Photos", emptyTitle: "No photos yet",
                         emptyText: "Add the folders where your photos live and Keepsake will bring them in.", offerFolders: true)
        case .favorites:
            PhotoBrowser(scope: .favorites, title: "Favorites", emptyTitle: "No favorites yet", emptyText: "Open a photo and press the heart to add it here.")
        case .videos:
            PhotoBrowser(scope: .videos, title: "Videos", emptyTitle: "No videos", emptyText: "")
        case .undated: DatesView()
        case .hidden:
            PhotoBrowser(scope: .hiddenDuplicates, title: "Hidden", emptyTitle: "Nothing hidden", emptyText: "Look-alike copies you hide appear here. They are never deleted.")
        case .search: SearchView()
        case .people: PeopleView()
        case .person(let id): PersonView(personId: id).id(id)
        case .places: PlacesView()
        case .lookalikes: LookAlikesView()
        case .folders: FoldersView()
        }
    }
}

// MARK: - First run

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var location = Library.defaultRoot

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "photo.stack.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Welcome to Keepsake").font(.largeTitle.bold())
            Text("One library for every photo you have — organized by date, place and the people in them.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 14) {
                point("lock.shield", "Your original folders are never touched",
                      "Keepsake only reads from them. Each photo is copied into the library and the copy is checked against the original.")
                point("square.on.square", "Duplicates are kept once",
                      "The same photo in Dropbox, OneDrive and Google Drive becomes a single photo in the library.")
                point("person.crop.rectangle.stack", "Everything stays on this Mac",
                      "Face recognition and search run here. No photo is uploaded anywhere.")
            }
            .frame(maxWidth: 560)

            GroupBox("Where should the library live?") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.tint)
                        Text(location.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { choose() }
                    }
                    Text(spaceNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
            }
            .frame(maxWidth: 560)

            Button("Create Library") { model.open(location, creating: true); model.selection = .folders }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func point(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var spaceNote: String {
        let parent = location.deletingLastPathComponent()
        let free = (try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        return "\(Format.bytes(free)) free on this disk. Photos that are already on the same disk take no extra space in the library (they are stored as space-sharing clones); photos downloaded from the cloud or copied from another disk do. You can move the library to a bigger drive later."
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose where to keep the library"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Picking an existing library opens it; picking any other folder puts the library inside it.
        let isLibrary = FileManager.default.fileExists(atPath: url.appendingPathComponent("Database/keepsake.sqlite").path)
        location = isLibrary ? url : url.appendingPathComponent("Keepsake Library", isDirectory: true)
    }
}

struct LibraryProblemView: View {
    @Environment(AppModel.self) private var model
    let problem: String

    var body: some View {
        ContentUnavailableView {
            Label("Library not available", systemImage: "externaldrive.badge.questionmark")
        } description: {
            Text(problem)
        } actions: {
            Button("Try Again") { model.open(model.libraryRoot, creating: false) }
                .buttonStyle(.borderedProminent)
            Button("Locate Library…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK, let url = panel.url { model.open(url, creating: false) }
            }
            Button("Start a New Library…") { model.libraryProblem = nil; model.needsWelcome = true }
        }
    }
}
