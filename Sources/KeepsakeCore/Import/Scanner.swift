import Foundation
import GRDB

public struct ScanSummary: Sendable {
    public var media = 0
    public var added = 0
    public var changed = 0
    public var missing = 0
    public var other = 0
    /// Empty online-only placeholders whose content is not on this Mac.
    public var unavailable = 0
}

public enum KeepsakeError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

/// Finds photos and videos in the folders the user added. Read-only: it lists files and
/// records what it saw, nothing else.
public final class Scanner: @unchecked Sendable {
    let library: Library

    public init(library: Library) { self.library = library }

    /// Adds the Photos app's library (including iCloud Photos) as a source.
    @discardableResult
    public func addApplePhotos() throws -> Source {
        try library.db.write { db in
            if let existing = try Source.fetchOne(db, sql: "SELECT * FROM source WHERE path = ?", arguments: [ApplePhotos.sourcePath]) { return existing }
            var source = Source(path: ApplePhotos.sourcePath, name: "Apple Photos")
            try source.insert(db)
            return source
        }
    }

    @discardableResult
    public func addSource(path rawPath: String) throws -> Source {
        // A Photos library is read through the Photos app, not as a folder: its folder mostly holds previews.
        if rawPath == ApplePhotos.sourcePath || (rawPath as NSString).pathExtension == "photoslibrary" { return try addApplePhotos() }
        let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
        let path = url.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw KeepsakeError.message("\(path) is not a folder.")
        }
        let libraryPath = library.root.standardizedFileURL.path
        if path == libraryPath || path.hasPrefix(libraryPath + "/") {
            throw KeepsakeError.message("That folder is inside the Keepsake library itself.")
        }
        let originalsPath = library.originalsURL.standardizedFileURL.path
        if path == originalsPath || path.hasPrefix(originalsPath + "/") {
            throw KeepsakeError.message("That folder is where Keepsake keeps its own originals.")
        }
        return try library.db.write { db in
            let existing = try Source.fetchAll(db)
            if let same = existing.first(where: { $0.path == path }) { return same }
            if let parent = existing.first(where: { path.hasPrefix($0.path + "/") }) {
                throw KeepsakeError.message("Already covered by the folder “\(parent.name)”.")
            }
            var source = Source(path: path, name: Self.displayName(for: url))
            try source.insert(db)
            // Folders inside the new one that were added earlier fold into it.
            for child in existing where child.path.hasPrefix(path + "/") {
                try db.execute(sql: "UPDATE sourceFile SET sourceId = ? WHERE sourceId = ?", arguments: [source.id, child.id])
                try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [child.id])
            }
            return source
        }
    }

    /// A folder Keepsake already reads has moved: a cloud app changed where it keeps its files
    /// (Dropbox moving into ~/Library/CloudStorage), or a disk or folder was renamed. Points the
    /// folder's record, and every file recorded under it, at the new place.
    ///
    /// What was already imported stays accounted for and is not read again: the next look
    /// through the folder finds the same files with the same sizes and dates. Files that were
    /// empty online-only placeholders before and have content now are picked up as new work.
    ///
    /// Nothing on disk is touched. This changes only where Keepsake looks.
    ///
    /// - Parameter force: skip the check that the new folder holds photos Keepsake knows from the old one.
    @discardableResult
    public func moveSource(id: Int64, to rawPath: String, force: Bool = false) throws -> Source {
        let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
        let path = url.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw KeepsakeError.message("\(path) is not a folder.")
        }
        let libraryPath = library.root.standardizedFileURL.path
        if path == libraryPath || path.hasPrefix(libraryPath + "/") {
            throw KeepsakeError.message("That folder is inside the Keepsake library itself.")
        }
        let originalsPath = library.originalsURL.standardizedFileURL.path
        if path == originalsPath || path.hasPrefix(originalsPath + "/") {
            throw KeepsakeError.message("That folder is where Keepsake keeps its own originals.")
        }

        let (source, known) = try library.db.read { db -> (Source, [String]) in
            guard let source = try Source.fetchOne(db, key: id) else {
                throw KeepsakeError.message("Keepsake no longer reads that folder.")
            }
            return (source, try String.fetchAll(db, sql: "SELECT path FROM sourceFile WHERE sourceId = ? ORDER BY id LIMIT 400", arguments: [id]))
        }
        if source.isApplePhotos { throw KeepsakeError.message("The Photos library is read through the Photos app and has no folder to move.") }
        if source.path == path { return source }
        if path.hasPrefix(source.path + "/") || source.path.hasPrefix(path + "/") {
            throw KeepsakeError.message("The new folder and the current one are inside each other. Choose where the folder itself now is.")
        }

        let oldPrefix = try Self.recordedPrefix(of: source, example: known.first)
        let newPrefix = Self.pathAsListed(url) + "/"

        // Pointing at the wrong folder would mark everything known as gone and bring in strangers,
        // so make sure this is recognizably the same folder: some photo Keepsake knows is in it.
        if !force, !known.isEmpty {
            let recognized = known.contains { file in
                file.hasPrefix(oldPrefix) && FileManager.default.fileExists(atPath: path + "/" + file.dropFirst(oldPrefix.count))
            }
            guard recognized else {
                throw KeepsakeError.message("None of the photos Keepsake knows from “\(source.name)” are in \(path). Choose the folder that holds the same photos.")
            }
        }

        return try library.db.write { db in
            let others = try Source.fetchAll(db).filter { $0.id != id }
            if let same = others.first(where: { $0.path == path }) {
                throw KeepsakeError.message("Keepsake already reads that folder as “\(same.name)”.")
            }
            if let parent = others.first(where: { path.hasPrefix($0.path + "/") }) {
                throw KeepsakeError.message("Already covered by the folder “\(parent.name)”.")
            }
            if let child = others.first(where: { $0.path.hasPrefix(path + "/") }) {
                throw KeepsakeError.message("The folder “\(child.name)”, which Keepsake also reads, is inside that one.")
            }
            // SQLite counts characters as Unicode scalars, which is not how Swift counts them
            // when a name carries a combining accent.
            let length = oldPrefix.unicodeScalars.count
            try db.execute(sql: "UPDATE sourceFile SET path = ? || substr(path, ?) WHERE sourceId = ? AND substr(path, 1, ?) = ?",
                           arguments: [newPrefix, length + 1, id, length, oldPrefix])
            var moved = source
            moved.path = path
            moved.name = Self.displayName(for: url)
            moved.scanError = nil
            try moved.update(db)
            // Where a photo came from is part of what search knows about it.
            for assetId in try Int64.fetchAll(db, sql: "SELECT DISTINCT assetId FROM sourceFile WHERE sourceId = ? AND assetId IS NOT NULL", arguments: [id]) {
                try SearchIndexer.reindex(db, assetId: assetId)
            }
            return moved
        }
    }

    /// How many of the photos Keepsake knows from a folder are present at a place it might be
    /// moved to. A cloud folder that is still being filled in after signing in holds only some
    /// of them; moving to it then would list the rest as gone. Looks at names only: no file is opened.
    public struct SourceMoveCheck: Sendable {
        public var known: Int
        public var present: Int
        public var allPresent: Bool { present == known }
    }

    public func checkMove(id: Int64, to rawPath: String) throws -> SourceMoveCheck {
        let path = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL.path
        let (source, known) = try library.db.read { db -> (Source, [String]) in
            guard let source = try Source.fetchOne(db, key: id) else {
                throw KeepsakeError.message("Keepsake no longer reads that folder.")
            }
            return (source, try String.fetchAll(db, sql: "SELECT path FROM sourceFile WHERE sourceId = ? AND status != 'missing' ORDER BY id", arguments: [id]))
        }
        let oldPrefix = try Self.recordedPrefix(of: source, example: known.first)
        var present = 0
        var st = stat()
        for file in known where file.hasPrefix(oldPrefix) {
            if lstat(path + "/" + file.dropFirst(oldPrefix.count), &st) == 0 { present += 1 }
        }
        return SourceMoveCheck(known: known.count, present: present)
    }

    /// Recorded files carry the path the system reported while the folder was read, which is not
    /// always spelled like the folder's own path (/var and /private/var are one place; a folder
    /// reached through a link is another case). Finds the spelling the records use, with its slash.
    static func recordedPrefix(of source: Source, example: String?) throws -> String {
        guard let example else { return source.path + "/" }
        guard let found = spellings(of: source.path).map({ $0 + "/" }).first(where: { example.hasPrefix($0) }) else {
            throw KeepsakeError.message("Keepsake can't match the files it recorded for “\(source.name)” to that folder's path.")
        }
        return found
    }

    /// The ways the system may spell one folder's path.
    static func spellings(of path: String) -> [String] {
        var result = [path]
        if let real = realpath(path, nil) {
            result.append(String(cString: real))
            free(real)
        }
        result.append(path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : "/private" + path)
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// A folder's path as it will appear in front of its files when Keepsake reads it, found the
    /// same way the folder is read.
    static func pathAsListed(_ url: URL) -> String {
        let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
        guard let child = children?.nextObject() as? URL else { return url.path }
        return child.deletingLastPathComponent().path
    }

    static func displayName(for url: URL) -> String {
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: "CloudStorage"), i + 1 < parts.count {
            // ~/Library/CloudStorage/OneDrive-Personal/Pictures → "OneDrive · Pictures"
            let provider = parts[i + 1].split(separator: "-").first.map(String.init) ?? parts[i + 1]
            let rest = parts.dropFirst(i + 2).joined(separator: "/")
            return rest.isEmpty ? provider : "\(provider) · \(rest)"
        }
        if let i = parts.firstIndex(of: "Dropbox") {
            let rest = parts.dropFirst(i + 1).joined(separator: "/")
            return rest.isEmpty ? "Dropbox" : "Dropbox · \(rest)"
        }
        if url.pathExtension == "photoslibrary" { return "Apple Photos · \(url.deletingPathExtension().lastPathComponent)" }
        return url.lastPathComponent
    }

    public func scan(_ source: Source, isCancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in }) throws -> ScanSummary {
        guard let sourceId = source.id else { throw KeepsakeError.message("Folder was not saved.") }
        let root = URL(fileURLWithPath: source.path)
        var isDir: ObjCBool = false
        func fail(_ message: String) -> KeepsakeError {
            try? library.db.write { try $0.execute(sql: "UPDATE source SET scanError = ? WHERE id = ?", arguments: [message, sourceId]) }
            return .message(message)
        }
        let isPhotos = source.isApplePhotos
        if isPhotos {
            // The first time, macOS asks the user; this waits for the answer.
            if ApplePhotos.access == .undetermined { _ = ApplePhotos.requestAccess() }
            guard ApplePhotos.access == .granted else {
                throw fail("Keepsake isn't allowed to see your Photos library. Allow it in System Settings › Privacy & Security › Photos, then choose Look Again.")
            }
        } else {
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                throw fail("This folder can't be reached right now. If it's on a drive or a cloud service, make sure that is connected.")
            }
            do {
                // Listing the top level surfaces a missing permission, which the deep scan would silently skip.
                _ = try FileManager.default.contentsOfDirectory(atPath: root.path)
            } catch {
                throw fail("Keepsake isn't allowed to read this folder. Allow it in System Settings › Privacy & Security › Files & Folders (or Full Disk Access), then choose Look Again.")
            }
        }

        struct Known { var id: Int64; var size: Int64; var mtime: Double; var status: SourceFileStatus }
        var known: [String: Known] = [:]
        try library.db.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT id, path, size, mtime, status FROM sourceFile WHERE sourceId = ?", arguments: [sourceId])
            while let row = try rows.next() {
                known[row["path"]] = Known(id: row["id"], size: row["size"], mtime: row["mtime"],
                                           status: SourceFileStatus(rawValue: row["status"]) ?? .pending)
            }
        }

        var summary = ScanSummary()
        var seen = Set<String>()
        var inserts: [SourceFile] = []
        var resets: [(id: Int64, size: Int64, mtime: Double, empty: Bool)] = []
        let libraryPath = library.root.standardizedFileURL.path
        let originalsPath = library.originalsURL.standardizedFileURL.path
        let now = Date().timeIntervalSince1970

        // Set when the folder was pointed somewhere else, or removed, while it was being read:
        // what this pass found then describes a place Keepsake no longer looks, and is dropped.
        var superseded = false
        func stillCurrent(_ db: Database) throws -> Bool {
            try String.fetchOne(db, sql: "SELECT path FROM source WHERE id = ?", arguments: [sourceId]) == source.path
        }

        func flush() throws {
            guard !inserts.isEmpty || !resets.isEmpty else { return }
            try library.db.write { db in
                guard try stillCurrent(db) else { superseded = true; return }
                for var file in inserts { try file.insert(db, onConflict: .ignore) }
                for reset in resets {
                    try db.execute(sql: """
                        UPDATE sourceFile SET size = ?, mtime = ?, status = ?, sha256 = NULL, assetId = NULL, error = NULL, processedAt = NULL
                        WHERE id = ?
                        """, arguments: [reset.size, reset.mtime, reset.empty ? "unavailable" : "pending", reset.id])
                }
            }
            inserts.removeAll(keepingCapacity: true)
            resets.removeAll(keepingCapacity: true)
        }

        /// Notes one photo or video seen in the source.
        func consider(path: String, size: Int64, mtime: Double) throws {
            summary.media += 1
            // A photo with no bytes is an online-only placeholder: the picture is in the
            // cloud, not here. It is recorded so the folder can't be reported as safe.
            let empty = size == 0
            if empty { summary.unavailable += 1 }
            seen.insert(path)
            if let existing = known[path] {
                let wasEmpty = existing.status == .unavailable
                if existing.size != size || abs(existing.mtime - mtime) > 1 || existing.status == .missing || wasEmpty != empty {
                    resets.append((existing.id, size, mtime, empty))
                    summary.changed += 1
                }
            } else {
                inserts.append(SourceFile(id: nil, sourceId: sourceId, path: path, size: size, mtime: mtime,
                                          status: empty ? .unavailable : .pending,
                                          sha256: nil, assetId: nil, error: nil, firstSeenAt: now, processedAt: nil))
                summary.added += 1
            }
            if inserts.count + resets.count >= 1000 { try flush() }
            if summary.media % 500 == 0 { progress(summary.media) }
        }

        var completed = true
        if isPhotos {
            let items = ApplePhotos.listItems(isCancelled: isCancelled, progress: progress)
            if isCancelled() { completed = false }
            for item in items { try consider(path: item.path, size: item.size, mtime: item.modified) }
        } else {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                throw fail("This folder can't be read right now.")
            }
            for case let url as URL in enumerator {
                if isCancelled() { completed = false; break }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isDirectory == true {
                    // Skip system folders, the library itself, the folder holding Keepsake's own originals
                    // (it may sit inside a cloud drive that is also a source), and any Photos library package.
                    let standardized = url.standardizedFileURL.path
                    if MediaKind.skippedDirectoryNames.contains(url.lastPathComponent) || standardized == libraryPath
                        || standardized == originalsPath || url.pathExtension == "photoslibrary" {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                guard MediaKind.type(forExtension: url.pathExtension) != nil else {
                    summary.other += 1
                    continue
                }
                try consider(path: url.path, size: Int64(values.fileSize ?? 0), mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
            }
        }
        try flush()

        if completed && !superseded {
            // Only a finished scan can say a file is gone.
            let gone = known.filter { !seen.contains($0.key) && $0.value.status != .missing }.map(\.value.id)
            summary.missing = gone.count
            let other = summary.other
            try library.db.write { db in
                guard try stillCurrent(db) else { return }
                for chunk in stride(from: 0, to: gone.count, by: 500) {
                    let ids = gone[chunk..<min(chunk + 500, gone.count)]
                    try db.execute(sql: "UPDATE sourceFile SET status = 'missing' WHERE id IN (\(ids.map(String.init).joined(separator: ",")))")
                }
                try db.execute(sql: "UPDATE source SET lastScanAt = ?, otherFileCount = ?, scanError = NULL WHERE id = ?", arguments: [Date().timeIntervalSince1970, other, sourceId])
            }
        }
        progress(summary.media)
        return summary
    }
}
