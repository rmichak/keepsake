import KeepsakeCore
import SwiftUI

/// The folders Keepsake reads from, and — for each — whether every picture in it is safely in the library.
struct FoldersView: View {
    @Environment(AppModel.self) private var model
    @State private var showingProblems: SourceAccount?
    @State private var suggestions: [FolderSuggestion] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Folders").font(.title2.bold())
                        Text("Keepsake reads these folders and copies what it finds into the library. It never changes, moves or deletes anything in them. Each folder below shows exactly how much of it is safely in the library, so you know when — and whether — the originals could go.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button { model.pickFolders() } label: { Label("Add Folder…", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("folders.add")
                }

                if !suggestions.isEmpty {
                    GroupBox("Found on this Mac") {
                        VStack(spacing: 0) {
                            ForEach(suggestions) { suggestion in
                                HStack {
                                    Image(systemName: suggestion.icon).frame(width: 22).foregroundStyle(.tint)
                                    VStack(alignment: .leading) {
                                        Text(suggestion.name)
                                        Text(suggestion.applePhotos ? "Everything in the Photos app. Originals kept in iCloud are downloaded as they are imported." : suggestion.displayPath)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if suggestion.applePhotos {
                                        Button("Add") { model.addApplePhotos() }
                                    } else if suggestion.browse {
                                        Button("Choose…") { model.pickFolders(startingAt: suggestion.url) }
                                    } else {
                                        Button("Add") { model.addFolders([suggestion.url]) }
                                    }
                                }
                                .padding(.vertical, 5)
                            }
                        }
                        .padding(4)
                    }
                }

                if model.accounts.isEmpty {
                    ContentUnavailableView("No folders yet", systemImage: "folder.badge.plus",
                                           description: Text("Add a folder above, or drag folders onto this window."))
                        .padding(.top, 20)
                }

                ForEach(model.accounts) { account in
                    SourceCard(account: account, showProblems: { showingProblems = account })
                }
            }
            .padding(20)
        }
        .navigationTitle("Folders")
        .navigationSubtitle(Format.count(model.accounts.count, "folder"))
        .sheet(item: $showingProblems) { account in
            ProblemsSheet(account: account)
        }
        .task(id: model.accounts.map(\.source.path)) {
            let existing = model.accounts.map(\.source.path)
            suggestions = await Task.detached { FolderSuggestion.find(excluding: existing) }.value
        }
        .task(id: model.status.phase) { model.refreshSummaries() }
    }
}

struct SourceCard: View {
    @Environment(AppModel.self) private var model
    let account: SourceAccount
    let showProblems: () -> Void
    @State private var confirmingRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.source.name).font(.headline)
                    Text(account.source.isApplePhotos ? "The Photos app's library, including iCloud Photos" : account.source.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Menu {
                    Button("Look Again for New Photos") { model.rescan() }
                    Button("Save a Report of Every File…") { saveReport() }
                    if account.source.isApplePhotos {
                        Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }
                    } else {
                        Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: account.source.path)) }
                        Button("This Folder Has Moved…") { model.moveSource(account.source) }
                    }
                    if account.errors > 0 {
                        Button("Try the Problem Files Again") {
                            try? model.library?.retryErrors(inSource: account.id)
                            model.rescan()
                        }
                    }
                    Divider()
                    Button("Stop Using This Folder…", role: .destructive) { confirmingRemove = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("source.menu")
            }

            if let problem = account.source.scanError {
                Label(problem, systemImage: "lock.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Look Again") { model.rescan() }
            }
            if account.source.lastScanAt == nil {
                if account.source.scanError == nil {
                    Label("Waiting to be looked through…", systemImage: "hourglass").foregroundStyle(.secondary)
                }
            } else if account.total == 0 {
                Label("No photos or videos found in this folder.", systemImage: "questionmark.folder").foregroundStyle(.secondary)
            } else {
                AccountBar(account: account)
                if account.fullyAccountedFor {
                    Label("All \(Format.count(account.present, "photo and video", "photos and videos")) in this folder are safely in your library.", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .font(.headline)
                    Text("Every file was copied (or matched to an identical copy) and the library's copy was read back and checked. \(account.duplicates > 0 ? "\(account.duplicates.formatted()) were repeats of photos already in the library. " : "")Save a report for a file-by-file list.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("\(account.safe.formatted()) of \(account.present.formatted()) safely in the library").font(.headline)
                    VStack(alignment: .leading, spacing: 5) {
                        if account.pending > 0 {
                            Label("\(account.pending.formatted()) waiting to be imported", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
                        }
                        if account.unavailable > 0 {
                            Label {
                                Text(account.unavailable == 1
                                     ? "1 is an online-only placeholder. The file name is here but the picture itself isn't on this Mac, so there is nothing to copy yet. Have the cloud app download it (for Dropbox: make the folder “available offline”), then choose Look Again. If the cloud app now keeps this folder somewhere else, choose This Folder Has Moved… from the ⋯ menu."
                                     : "\(account.unavailable.formatted()) are online-only placeholders. The file names are here but the pictures themselves aren't on this Mac, so there is nothing to copy yet. Have the cloud app download them (for Dropbox: make the folder “available offline”), then choose Look Again. If the cloud app now keeps this folder somewhere else, choose This Folder Has Moved… from the ⋯ menu.")
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "icloud.slash")
                            }
                            .foregroundStyle(.orange)
                        }
                        if account.errors > 0 {
                            Label("\(account.errors.formatted()) couldn't be read", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                        if account.unavailable + account.errors + account.pending > 0 {
                            Button("Show These Files…", action: showProblems).buttonStyle(.link)
                        }
                    }
                    .font(.callout)
                    Label("Don't remove anything from this folder yet.", systemImage: "hand.raised.fill")
                        .font(.callout.weight(.medium))
                }
                if account.missing > 0 {
                    Text("\(account.missing.formatted()) files that were here earlier are no longer in the folder.").font(.caption).foregroundStyle(.secondary)
                }
                if account.source.otherFileCount > 0 {
                    Text("\(account.source.otherFileCount.formatted()) other files (documents and so on) were left alone.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Stop using “\(account.source.name)”?", isPresented: $confirmingRemove) {
            Button("Stop Using Folder", role: .destructive) { model.removeSource(account.source) }
        } message: {
            Text("Photos already imported from it stay in your library. The folder itself is not touched.")
        }
    }

    private func saveReport() {
        guard let library = model.library else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Keepsake report - \(account.source.name.replacingOccurrences(of: "/", with: "-")).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try library.writeAccountingReport(sourceId: account.id, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            model.message = "The report couldn't be saved: \(error.localizedDescription)"
        }
    }
}

/// One bar showing what share of a folder is safe, waiting, or a problem.
struct AccountBar: View {
    let account: SourceAccount

    var body: some View {
        GeometryReader { geo in
            let total = max(1, account.present)
            HStack(spacing: 1) {
                segment(account.imported, total, geo.size.width, .green)
                segment(account.duplicates, total, geo.size.width, .teal)
                segment(account.pending, total, geo.size.width, .gray.opacity(0.5))
                segment(account.unavailable, total, geo.size.width, .orange)
                segment(account.errors, total, geo.size.width, .red)
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .help("Green: copied into the library. Teal: identical to a photo already there. Gray: waiting. Orange: not on this Mac. Red: couldn't be read.")
    }

    @ViewBuilder
    private func segment(_ count: Int, _ total: Int, _ width: CGFloat, _ color: Color) -> some View {
        if count > 0 {
            color.frame(width: max(2, width * CGFloat(count) / CGFloat(total)))
        }
    }
}

struct ProblemsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: SourceAccount
    @State private var problems: [SourceProblem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Files not yet in the library").font(.title3.bold())
            Text(account.source.name).foregroundStyle(.secondary)
            List(problems) { problem in
                HStack(alignment: .top) {
                    Image(systemName: icon(problem.status)).foregroundStyle(color(problem.status)).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.source.isApplePhotos ? (problem.path as NSString).lastPathComponent : problem.path.replacingOccurrences(of: account.source.path + "/", with: ""))
                            .lineLimit(2).truncationMode(.middle)
                        Text(problem.error ?? text(problem.status)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: problem.path)]) } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless)
                        .help("Show in Finder")
                }
            }
            HStack {
                if problems.count >= 2000 { Text("Showing the first 2,000. Save a report for the full list.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 680, height: 520)
        .task { problems = (try? model.library?.problems(inSource: account.id)) ?? [] }
    }

    private func icon(_ status: SourceFileStatus) -> String {
        switch status {
        case .unavailable: return "icloud.slash"
        case .error: return "exclamationmark.triangle"
        default: return "arrow.down.circle"
        }
    }

    private func color(_ status: SourceFileStatus) -> Color {
        switch status {
        case .unavailable: return .orange
        case .error: return .red
        default: return .secondary
        }
    }

    private func text(_ status: SourceFileStatus) -> String {
        switch status {
        case .unavailable: return "Online-only placeholder: the picture isn't on this Mac"
        case .pending: return "Waiting to be imported"
        default: return ""
        }
    }
}

/// Likely photo folders on this Mac, offered as shortcuts.
struct FolderSuggestion: Identifiable, Sendable {
    var name: String
    var url: URL
    var icon: String
    /// Cloud folders are big and mixed: instead of adding the whole thing, open the folder chooser there.
    var browse = false
    /// The Photos app's library, read through Photos rather than as a folder.
    var applePhotos = false
    var id: String { url.path }
    var displayPath: String { url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    /// Looks only at folder names in a few well-known spots. It deliberately does not look
    /// inside cloud folders: macOS asks permission for that, and a prompt should follow a
    /// choice the user made, not appear out of nowhere.
    static func find(excluding existing: [String]) -> [FolderSuggestion] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var found: [FolderSuggestion] = []
        let photoNames: Set<String> = ["pictures", "photos", "camera roll", "my pictures", "images"]

        func isDirectory(_ url: URL) -> Bool {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
        func names(in url: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }

        // Cloud folders managed by macOS (OneDrive, Google Drive, newer Dropbox…)
        let cloud = home.appendingPathComponent("Library/CloudStorage")
        for provider in names(in: cloud) {
            let label = provider.split(separator: "-").first.map(String.init) ?? provider
            found.append(FolderSuggestion(name: "\(label) — choose a folder…", url: cloud.appendingPathComponent(provider), icon: "cloud", browse: true))
        }
        // Classic Dropbox folder
        let dropbox = home.appendingPathComponent("Dropbox")
        if isDirectory(dropbox) {
            let hits = names(in: dropbox).filter { photoNames.contains($0.lowercased()) || $0.lowercased().hasPrefix("camera uploads") }
            for hit in hits where isDirectory(dropbox.appendingPathComponent(hit)) {
                found.append(FolderSuggestion(name: "Dropbox · \(hit)", url: dropbox.appendingPathComponent(hit), icon: "shippingbox"))
            }
            if hits.isEmpty { found.append(FolderSuggestion(name: "Dropbox — choose a folder…", url: dropbox, icon: "shippingbox", browse: true)) }
        }
        // Apple Photos (read through the Photos app, so iCloud Photos is included) and the Pictures folder
        let pictures = home.appendingPathComponent("Pictures")
        if names(in: pictures).contains(where: { $0.hasSuffix(".photoslibrary") }) {
            found.append(FolderSuggestion(name: "Apple Photos, including iCloud Photos", url: URL(fileURLWithPath: "/System/Applications/Photos.app"),
                                          icon: "photo.on.rectangle", applePhotos: true))
        }
        if isDirectory(pictures) { found.append(FolderSuggestion(name: "Pictures folder", url: pictures, icon: "folder")) }
        // External drives
        for volume in names(in: URL(fileURLWithPath: "/Volumes")) {
            let url = URL(fileURLWithPath: "/Volumes").appendingPathComponent(volume)
            if (try? url.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) == false {
                found.append(FolderSuggestion(name: "\(volume) — choose a folder…", url: url, icon: "externaldrive", browse: true))
            }
        }

        return found.filter { suggestion in
            if suggestion.applePhotos { return !existing.contains(ApplePhotos.sourcePath) }
            let path = suggestion.url.standardizedFileURL.path
            return !existing.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }
}
