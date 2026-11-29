import Foundation
import GRDB

/// Looks after originals that are kept outside the library folder: in a cloud drive, or on
/// another disk.
///
/// With a cloud drive the aim is that the photos never have to fit on this Mac. Each original
/// is copied in and verified as usual; the drive's own app uploads it; and once macOS reports
/// it uploaded, this Mac's copy is handed back and the file becomes online-only. It downloads
/// again by itself whenever it is opened. Thumbnails, faces and the catalog stay local, so
/// browsing and search never wait on the network.
public enum OriginalsStore {
    public enum State: Sendable {
        /// An ordinary file on this Mac, not managed by a cloud drive.
        case local
        /// In a cloud drive and still being uploaded: the only complete copy is here.
        case uploading
        /// Uploaded, and also still on this Mac.
        case uploadedAndHere
        /// Uploaded, and this Mac's copy handed back.
        case onlineOnly
        case missing
    }

    public static func state(of url: URL) -> State {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return .missing }
        let dataless = (st.st_flags & 0x4000_0000) != 0   // SF_DATALESS
        if dataless { return .onlineOnly }
        // A fresh URL each time: resource values are cached on the URL object.
        let fresh = URL(fileURLWithPath: url.path)
        let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
        guard values?.isUbiquitousItem == true else { return .local }
        return values?.ubiquitousItemIsUploaded == true ? .uploadedAndHere : .uploading
    }

    // MARK: Moving originals to their new home

    /// How many originals are still in the library's own folder, waiting to move (counted up to a cap).
    public static func waitingToMove(library: Library, upTo cap: Int = 200_000) -> Int {
        guard library.originalsMoved,
              let enumerator = FileManager.default.enumerator(at: library.legacyOriginalsURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { count += 1 }
            if count >= cap { break }
        }
        return count
    }

    /// How much the user allows Keepsake to put in the other place, in bytes (nil = no limit).
    /// Cloud storage is often shared with other things — a full Google account stops Gmail —
    /// so Keepsake never has to be trusted with all of it.
    public static func budget(library: Library) -> Int64? {
        guard let gb = Double(library.setting("originalsLimitGB") ?? ""), gb > 0 else { return nil }
        return Int64(gb * 1_000_000_000)
    }

    /// Bytes of originals already moved out of the library folder.
    public static func movedBytes(library: Library) -> Int64 {
        guard library.originalsMoved else { return 0 }
        let total = ((try? library.db.read { try Int64.fetchOne($0, sql: "SELECT COALESCE(SUM(fileSize), 0) FROM asset") }) ?? nil) ?? 0
        var stillHere: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: library.legacyOriginalsURL, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values?.isRegularFile == true { stillHere += Int64(values?.fileSize ?? 0) }
            }
        }
        return max(0, total - stillHere)
    }

    /// True when the limit the user set leaves no room for more originals in the other place.
    public static func budgetReached(library: Library) -> Bool {
        guard let budget = budget(library: library) else { return false }
        return movedBytes(library: library) >= budget
    }

    /// Moves up to `limit` originals from the library's own folder to where originals live now.
    /// Each one is copied, the copy is read back and compared with the fingerprint taken at
    /// import, and only then is the old file removed.
    @discardableResult
    public static func relocateNext(library: Library, limit: Int) -> (moved: Int, failed: Int) {
        guard library.originalsMoved,
              let enumerator = FileManager.default.enumerator(at: library.legacyOriginalsURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return (0, 0) }
        let base = library.root.standardizedFileURL.path + "/"
        var moved = 0, failed = 0
        var room = budget(library: library).map { $0 - movedBytes(library: library) }
        for case let url as URL in enumerator {
            if moved + failed >= limit { break }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if let left = room {
                if left < size { continue }   // over the limit the user set: this one stays on this Mac
                room = left - size
            }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(base) else { continue }
            let relPath = String(path.dropFirst(base.count))
            // Only files the catalog knows, and has finished analysing, are moved: analysis reads the
            // original, and that should never have to wait on a cloud drive. Anything else stays put.
            guard let sha = try? library.db.read({ try String.fetchOne($0, sql: "SELECT sha256 FROM asset WHERE relPath = ? AND analysisVersion > 0", arguments: [relPath]) }) else { continue }
            if moveOne(from: url, to: library.url(forRelPath: relPath), expecting: sha, readOnly: !library.originalsInCloud) { moved += 1 } else { failed += 1 }
        }
        return (moved, failed)
    }

    static func moveOne(from source: URL, to destination: URL, expecting sha: String, readOnly: Bool) -> Bool {
        let fm = FileManager.default
        do { try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true) } catch { return false }
        if !fm.fileExists(atPath: destination.path) {
            let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(sha.prefix(16)).keepsake-partial")
            try? fm.removeItem(at: partial)
            guard copyfile(source.path, partial.path, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 else {
                try? fm.removeItem(at: partial)
                return false
            }
            chmod(partial.path, 0o644)
            guard (try? Ingestor.sha256(of: partial)) == sha, rename(partial.path, destination.path) == 0 else {
                try? fm.removeItem(at: partial)
                return false
            }
            if readOnly { chmod(destination.path, 0o444) }
        } else if (try? Ingestor.sha256(of: destination)) != sha {
            // A file is already at the destination. It only counts as this photo if its bytes match;
            // reading it downloads it first if it is online-only. Anything else — different content,
            // or a download that fails — leaves both files exactly where they are.
            return false
        }
        // The copy at the destination has been read and matches the fingerprint taken at import.
        // Only now may the old one go.
        chmod(source.path, 0o644)
        return (try? fm.removeItem(at: source)) != nil
    }

    // MARK: Handing local copies back to the cloud drive

    /// For originals kept in a cloud drive: hands back this Mac's copy of every photo that has
    /// been analysed and that macOS reports as fully uploaded. Returns how many were released
    /// and how many are still uploading.
    @discardableResult
    public static func releaseUploaded(library: Library, limit: Int = 500) -> (released: Int, uploading: Int) {
        guard library.originalsInCloud, library.boolSetting("releaseOriginals", default: true) else { return (0, 0) }
        let candidates: [(id: Int64, relPath: String)] = (try? library.db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, relPath FROM asset WHERE released = 0 AND analysisVersion > 0 ORDER BY id").map { ($0["id"], $0["relPath"]) }
        }) ?? []
        var released: [Int64] = []
        var uploading = 0
        for candidate in candidates {
            if released.count >= limit { break }
            let url = library.url(forRelPath: candidate.relPath)
            // An original that hasn't been moved over (and verified) yet is not in the cloud, whatever
            // happens to sit at that path there.
            if FileManager.default.fileExists(atPath: library.root.appendingPathComponent(candidate.relPath).path) { continue }
            switch state(of: url) {
            case .onlineOnly:
                released.append(candidate.id)
            case .uploadedAndHere:
                // The drive refuses this unless its own copy is complete, so nothing can be lost here.
                if (try? FileManager.default.evictUbiquitousItem(at: url)) != nil { released.append(candidate.id) }
            case .uploading:
                uploading += 1
            case .local, .missing:
                break   // not moved to the cloud folder yet
            }
        }
        if !released.isEmpty {
            try? library.db.write { db in
                for chunk in stride(from: 0, to: released.count, by: 500) {
                    let ids = released[chunk..<min(chunk + 500, released.count)]
                    try db.execute(sql: "UPDATE asset SET released = 1 WHERE id IN (\(ids.map(String.init).joined(separator: ",")))")
                }
            }
        }
        return (released.count, uploading)
    }

    /// Hands this Mac's copy of an uploaded original straight back to the cloud drive: it was only
    /// downloaded to be read. The drive refuses unless its own copy is complete.
    public static func handBack(_ url: URL) {
        if state(of: url) == .uploadedAndHere { try? FileManager.default.evictUbiquitousItem(at: url) }
    }

    /// Notes that an original was brought back to this Mac (it was opened), so it is handed back again later.
    public static func markLocal(library: Library, assetId: Int64) {
        try? library.db.write { try $0.execute(sql: "UPDATE asset SET released = 0 WHERE id = ? AND released = 1", arguments: [assetId]) }
    }

    public struct Summary: Sendable {
        public var location: URL
        public var inCloud = false
        public var waitingToMove = 0
        public var onlineOnly = 0
        public var onThisMac = 0

        public init(location: URL) { self.location = location }
    }

    public static func summary(library: Library) -> Summary {
        var s = Summary(location: library.originalsURL)
        s.inCloud = library.originalsInCloud
        s.waitingToMove = waitingToMove(library: library, upTo: 100_000)
        s.onlineOnly = ((try? library.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM asset WHERE released = 1") }) ?? nil) ?? 0
        let total = ((try? library.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM asset") }) ?? nil) ?? 0
        s.onThisMac = total - s.onlineOnly
        return s
    }
}
