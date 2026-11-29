import CryptoKit
import Foundation
import GRDB

/// Brings one source file into the library, safely:
///
///  1. fingerprint the file (SHA-256)
///  2. if those exact bytes are already in the library, just note that this file is a copy
///  3. otherwise copy it in, re-read the copy and check the fingerprint matches
///
/// The source file is opened for reading only. Nothing is ever moved, renamed or deleted
/// in the folder it came from.
public final class Ingestor: @unchecked Sendable {
    public enum Outcome: Sendable {
        case imported(Int64)
        case duplicate(Int64)
        case failed(String)
        /// Left for later (for example, not enough disk space right now).
        case deferred(String)
    }

    let library: Library
    private let commitLock = NSLock()
    private let libraryDevice: dev_t

    // Cloud downloads can fail for a while (app not running, offline). Track that so a
    // service that isn't answering is left alone for a bit instead of being asked thousands of times.
    private let cloudLock = NSLock()
    // Kept per service, so OneDrive being signed out doesn't hold up Google Drive or iCloud.
    private var cloudFailuresInARow: [String: Int] = [:]
    private var cloudBlockedUntil: [String: Date] = [:]
    private var cloudAttempts: [Int64: Int] = [:]

    /// Never let free disk space drop below this while importing. Measured against space
    /// that counts what macOS can reclaim on demand.
    public var reserveBytes: Int64

    /// Never let the space that is free this instant drop below this while importing.
    public var floorBytes: Int64

    /// Whether bringing in `needed` more bytes leaves enough room. Both measures must hold.
    ///
    /// `reclaimableFree` counts space macOS promises to free on demand, and the reserve is kept
    /// against it. But that promise is kept late, and a startup disk with nothing actually free
    /// stalls the whole Mac, so a smaller floor is also kept against what is free right now.
    /// Photos still waiting to upload to a cloud drive cannot be reclaimed, so an upload that
    /// falls behind the import shows up only in the second measure.
    public static func hasRoom(needed: Int64, reclaimableFree: Int64, freeNow: Int64, reserve: Int64, floor: Int64) -> Bool {
        reclaimableFree - needed >= reserve && freeNow - needed >= floor
    }

    /// The reserve and floor a library's settings ask for, in bytes. The floor never exceeds the reserve.
    public static func spaceLimits(for library: Library) -> (reserve: Int64, floor: Int64) {
        let gigabyte = 1_073_741_824.0
        let reserve = (Double(library.setting("reserveGB") ?? "") ?? 10) * gigabyte
        let floor = min((Double(library.setting("minFreeGB") ?? "") ?? 8) * gigabyte, reserve)
        return (Int64(reserve), Int64(floor))
    }

    /// Nil when there is room for `needed` more bytes; otherwise what to tell the user.
    private func waitingForSpace(needed: Int64) -> String? {
        let reclaimable = library.freeSpace(), now = library.freeSpaceNow()
        if Self.hasRoom(needed: needed, reclaimableFree: reclaimable, freeNow: now, reserve: reserveBytes, floor: floorBytes) { return nil }
        return "Waiting for disk space (\(ByteCountFormatter.string(fromByteCount: min(reclaimable, now), countStyle: .file)) free)"
    }

    /// Files that were online-only before Keepsake read them are handed back to the cloud
    /// provider afterwards, so importing doesn't permanently fill the disk.
    public var evictAfterImport: Bool

    public init(library: Library) {
        self.library = library
        var st = stat()
        libraryDevice = stat(library.root.path, &st) == 0 ? st.st_dev : 0
        (reserveBytes, floorBytes) = Self.spaceLimits(for: library)
        evictAfterImport = library.boolSetting("evictAfterImport", default: true)
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let done: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return true }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func ingest(_ file: SourceFile) -> Outcome {
        guard let fileId = file.id else { return .failed("Not saved") }
        if ApplePhotos.isPhotosPath(file.path) { return ingestFromApplePhotos(file, fileId: fileId) }
        let url = URL(fileURLWithPath: file.path)
        guard let mediaType = MediaKind.type(forExtension: url.pathExtension) else {
            return fail(fileId, "Not a photo or video")
        }

        var st = stat()
        guard lstat(file.path, &st) == 0 else { return fail(fileId, "The file is no longer there") }
        let onlineOnly = (st.st_flags & 0x4000_0000) != 0   // SF_DATALESS: a cloud placeholder
        let sameVolume = st.st_dev == libraryDevice
        // A copy on the same APFS volume is a clone and takes no extra room; downloads and
        // cross-volume copies do.
        let needed: Int64 = (onlineOnly || !sameVolume) ? Int64(st.st_size) : 0
        if needed > 0 {
            if let waiting = waitingForSpace(needed: needed) { return .deferred(waiting) }
        } else {
            let free = library.freeSpace()
            if free < 512 << 20 {
                return .deferred("Waiting for disk space (\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free)")
            }
        }

        let provider = Self.cloudProviderName(for: file.path)
        let waiting = "Waiting for \(provider) — open the \(provider) app and make sure it's signed in and online"
        if onlineOnly, cloudIsBlocked(provider) { return .deferred(waiting) }

        let hash: String
        do {
            hash = try Self.sha256(of: url)
            if onlineOnly { cloudSucceeded(provider) }
        } catch {
            guard onlineOnly else { return fail(fileId, "Couldn't read the file: \(error.localizedDescription)") }
            // An online-only file that wouldn't download. Usually the cloud app isn't running or
            // the Mac is offline, so try again later; give up on a file only after several tries.
            if cloudFailed(fileId, provider) >= 4 {
                return fail(fileId, "This photo is online-only and \(provider) couldn't download it. Open the \(provider) app, check that it's signed in, then choose “Try the Problem Files Again”.")
            }
            return .deferred(waiting)
        }

        let outcome = commit(fileId: fileId, contentURL: url, name: url.lastPathComponent, size: Int64(st.st_size), mtime: file.mtime,
                             mediaType: mediaType, hash: hash, details: nil)
        if onlineOnly && evictAfterImport { try? FileManager.default.evictUbiquitousItem(at: url) }
        return outcome
    }

    /// An item from the Photos app: have Photos write out the original (fetching it from iCloud
    /// if need be), then bring that file in like any other.
    private func ingestFromApplePhotos(_ file: SourceFile, fileId: Int64) -> Outcome {
        guard let item = ApplePhotos.parse(file.path) else { return fail(fileId, "Unrecognized Photos item") }
        // Without permission Photos reports nothing at all, which must not be mistaken for "the photo is gone".
        guard ApplePhotos.access == .granted else {
            return .deferred("Waiting for permission to read Photos — allow Keepsake in System Settings › Privacy & Security › Photos")
        }
        if let waiting = waitingForSpace(needed: file.size) { return .deferred(waiting) }
        let waiting = "Waiting for iCloud Photos — check the internet connection"
        if cloudIsBlocked("iCloud Photos") { return .deferred(waiting) }

        let incoming = library.root.appendingPathComponent("Incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let ext = (item.filename as NSString).pathExtension
        let temp = incoming.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
        defer { try? FileManager.default.removeItem(at: temp) }

        let details: ApplePhotos.Details
        do {
            details = try ApplePhotos.export(identifier: item.identifier, to: temp)
            cloudSucceeded("iCloud Photos")
        } catch ApplePhotos.ExportError.gone {
            return fail(fileId, "This item is no longer in the Photos library")
        } catch {
            if cloudFailed(fileId, "iCloud Photos") >= 4 { return fail(fileId, "Photos couldn't provide the original: \(error.localizedDescription)") }
            return .deferred(waiting)
        }

        let mediaType = MediaKind.type(forExtension: ext) ?? (details.isVideo ? .video : .photo)
        let size = Int64((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard size > 0, let hash = try? Self.sha256(of: temp) else { return fail(fileId, "Photos produced an empty file") }
        return commit(fileId: fileId, contentURL: temp, name: item.filename, size: size, mtime: file.mtime, mediaType: mediaType, hash: hash, details: details)
    }

    // MARK: Cloud patience

    private func cloudIsBlocked(_ provider: String) -> Bool {
        cloudLock.lock(); defer { cloudLock.unlock() }
        return Date() < (cloudBlockedUntil[provider] ?? .distantPast)
    }

    private func cloudSucceeded(_ provider: String) {
        cloudLock.lock()
        cloudFailuresInARow[provider] = 0
        cloudLock.unlock()
    }

    /// Notes a failed download and returns how many times this file has now failed.
    private func cloudFailed(_ fileId: Int64, _ provider: String) -> Int {
        cloudLock.lock(); defer { cloudLock.unlock() }
        cloudFailuresInARow[provider, default: 0] += 1
        cloudAttempts[fileId, default: 0] += 1
        if cloudFailuresInARow[provider, default: 0] >= 3 { cloudBlockedUntil[provider] = Date().addingTimeInterval(600) }
        return cloudAttempts[fileId] ?? 1
    }

    // MARK: Commit

    private func metadata(of url: URL, mediaType: MediaType, mtime: Double, details: ApplePhotos.Details?) -> ExtractedMetadata {
        var m = MetadataExtractor.extract(url: url, mediaType: mediaType, fileDate: details == nil ? Date(timeIntervalSince1970: mtime) : nil)
        if let details {
            // Photos' own record fills in whatever the file itself doesn't say.
            if m.takenAt == nil || m.takenAtSource == .saved, let created = details.created {
                m.takenAt = WallClock.from(instant: created)
                m.takenAtSource = .sidecar
                m.suggestedTakenAt = nil
                m.suggestedDateSource = nil
            }
            if m.latitude == nil, let lat = details.latitude, let lon = details.longitude { m.setLocation(lat, lon) }
        }
        return m
    }

    /// The shared second half of every import: recognise an exact duplicate, or copy the bytes
    /// into the library, verify the copy and record it.
    private func commit(fileId: Int64, contentURL: URL, name: String, size: Int64, mtime: Double, mediaType: MediaType, hash: String,
                        details: ApplePhotos.Details?) -> Outcome {
        func existingAsset() -> Int64? {
            try? library.db.read { try Int64.fetchOne($0, sql: "SELECT id FROM asset WHERE sha256 = ?", arguments: [hash]) }
        }

        var meta: ExtractedMetadata?
        if existingAsset() == nil { meta = metadata(of: contentURL, mediaType: mediaType, mtime: mtime, details: details) }

        commitLock.lock()
        defer { commitLock.unlock() }

        if let assetId = existingAsset() {
            do {
                try library.db.write { db in
                    try db.execute(sql: "UPDATE sourceFile SET status = 'duplicate', sha256 = ?, assetId = ?, error = NULL, processedAt = ? WHERE id = ?",
                                   arguments: [hash, assetId, Date().timeIntervalSince1970, fileId])
                    try SearchIndexer.reindex(db, assetId: assetId)
                }
            } catch { return fail(fileId, error.localizedDescription) }
            return .duplicate(assetId)
        }

        let m = meta ?? metadata(of: contentURL, mediaType: mediaType, mtime: mtime, details: details)
        let relPath = destinationPath(name: name, takenAt: m.takenAt, hash: hash)
        // New photos always land in the library's own folder. If originals are kept elsewhere (a
        // cloud drive, another disk) they are moved there afterwards, once analysed, so importing
        // and analysis never depend on that other place being reachable.
        let destination = library.root.appendingPathComponent(relPath)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return fail(fileId, "Couldn't create the library folder: \(error.localizedDescription)") }

        // Copy under a temporary name first, so a copy interrupted by a crash or a power cut can
        // never be mistaken for a finished photo. COPYFILE_CLONE: instant copy-on-write clone
        // when possible, ordinary copy otherwise.
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(hash.prefix(16)).keepsake-partial")
        try? FileManager.default.removeItem(at: partial)
        if copyfile(contentURL.path, partial.path, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: partial)
            return fail(fileId, "Copy failed: \(reason)")
        }

        // Trust nothing: read the library copy back and compare fingerprints.
        let copiedHash = try? Self.sha256(of: partial)
        guard copiedHash == hash else {
            try? FileManager.default.removeItem(at: partial)
            return fail(fileId, "The copy didn't match the original and was discarded")
        }
        guard rename(partial.path, destination.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: partial)
            return fail(fileId, "Couldn't put the copy in place: \(reason)")
        }
        chmod(destination.path, 0o444)   // originals in the library are read-only

        let now = Date().timeIntervalSince1970
        var place = ResolvedPlace()
        if let lat = m.latitude, let lon = m.longitude { place = .resolve(latitude: lat, longitude: lon) }
        var asset = Asset(
            id: nil, sha256: hash, relPath: relPath, originalName: name, fileSize: size,
            mediaType: mediaType, ext: (name as NSString).pathExtension.lowercased(), width: m.width, height: m.height,
            takenAt: m.takenAt, takenAtSource: m.takenAtSource, latitude: m.latitude, longitude: m.longitude,
            cameraMake: m.cameraMake, cameraModel: m.cameraModel, duration: m.duration, dhash: nil,
            country: place.country, admin: place.admin, city: place.city, placeName: place.placeName,
            geoSource: m.latitude != nil ? "gps" : nil, geoEnriched: false, importedAt: now, verifiedAt: now,
            analysisVersion: 0, analysisError: nil, faceCount: 0, hidden: false, favorite: details?.favorite ?? false, note: nil, dupGroupId: nil,
            suggestedTakenAt: m.suggestedTakenAt, suggestedDateSource: m.suggestedDateSource)
        do {
            try library.db.write { db in
                try asset.insert(db)
                try db.execute(sql: "UPDATE sourceFile SET status = 'imported', sha256 = ?, assetId = ?, error = NULL, processedAt = ? WHERE id = ?",
                               arguments: [hash, asset.id, now, fileId])
                try SearchIndexer.reindex(db, assetId: asset.id!)
            }
        } catch {
            chmod(destination.path, 0o644)
            try? FileManager.default.removeItem(at: destination)
            return fail(fileId, "Couldn't record the photo: \(error.localizedDescription)")
        }
        return .imported(asset.id!)
    }

    /// "OneDrive", "Google Drive"… from a path under ~/Library/CloudStorage; "the cloud service" otherwise.
    static func cloudProviderName(for path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "CloudStorage"), i + 1 < parts.count else { return "the cloud service" }
        let raw = parts[i + 1].split(separator: "-").first.map(String.init) ?? parts[i + 1]
        return raw == "GoogleDrive" ? "Google Drive" : raw
    }

    private func fail(_ fileId: Int64, _ message: String) -> Outcome {
        try? library.db.write { db in
            try db.execute(sql: "UPDATE sourceFile SET status = 'error', error = ?, processedAt = ? WHERE id = ?",
                           arguments: [message, Date().timeIntervalSince1970, fileId])
        }
        return .failed(message)
    }

    /// `Originals/2015/07/IMG_1234.jpg`, with a short fingerprint added when the name is taken.
    private func destinationPath(name: String, takenAt: Double?, hash: String) -> String {
        var folder = "Originals/Undated"
        if let takenAt {
            let c = WallClock.components(takenAt)
            folder = String(format: "Originals/%04d/%02d", c.year, c.month)
        }
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let candidate = "\(folder)/\(safe)"
        // Free in both places a file could be: where originals live now, and the library's own folder.
        let taken = FileManager.default.fileExists(atPath: library.url(forRelPath: candidate).path)
            || FileManager.default.fileExists(atPath: library.root.appendingPathComponent(candidate).path)
        if !taken { return candidate }
        let stem = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        return "\(folder)/\(stem)-\(hash.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
    }
}

// MARK: - Accounting

/// Where every file in a source folder stands. This is what tells the user whether a
/// folder is fully safe in the library.
public struct SourceAccount: Sendable, Identifiable {
    public var source: Source
    public var total = 0
    public var pending = 0
    public var imported = 0
    public var duplicates = 0
    public var errors = 0
    public var missing = 0
    /// Online-only placeholders: listed in the folder, but the picture isn't on this Mac.
    public var unavailable = 0
    public var bytes: Int64 = 0

    public var id: Int64 { source.id ?? 0 }
    /// Files that are in the library, verified.
    public var safe: Int { imported + duplicates }
    /// Files still present in the folder.
    public var present: Int { total - missing }
    /// True when every photo and video still in the folder has a verified copy in the library.
    /// Placeholders count against this: a folder with pictures that were never downloaded is not safe.
    public var fullyAccountedFor: Bool { source.lastScanAt != nil && present > 0 && safe == present }
}

extension Library {
    public func sourceAccounts() throws -> [SourceAccount] {
        try db.read { db in
            let sources = try Source.fetchAll(db, sql: "SELECT * FROM source ORDER BY name COLLATE NOCASE")
            var accounts: [Int64: SourceAccount] = [:]
            for source in sources { accounts[source.id!] = SourceAccount(source: source) }
            let rows = try Row.fetchAll(db, sql: "SELECT sourceId, status, COUNT(*) AS n, SUM(size) AS bytes FROM sourceFile GROUP BY sourceId, status")
            for row in rows {
                let id: Int64 = row["sourceId"], n: Int = row["n"]
                guard var account = accounts[id] else { continue }
                account.total += n
                account.bytes += (row["bytes"] as Int64?) ?? 0
                switch SourceFileStatus(rawValue: row["status"]) ?? .pending {
                case .pending: account.pending += n
                case .imported: account.imported += n
                case .duplicate: account.duplicates += n
                case .error: account.errors += n
                case .missing: account.missing += n
                case .unavailable: account.unavailable += n
                }
                accounts[id] = account
            }
            return sources.compactMap { accounts[$0.id!] }
        }
    }
}
