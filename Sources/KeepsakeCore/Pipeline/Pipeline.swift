import Foundation
import GRDB
import IOKit.ps

/// The background worker. It keeps going until everything the user pointed it at is
/// imported, analysed and sorted into people, and picks up where it left off after a
/// restart because every step records its progress in the catalog.
///
/// Three lanes run side by side, so a slow or stuck one never holds up the others:
///
///   scanning   looks through the folders for new files (when asked, and every few hours)
///   importing  fingerprint → dedupe → verified copy, a few files at a time
///   the rest   analyse photos (thumbnail, labels, faces), recognise people, tidy up
///
/// "Stuck" is real: the first read of a cloud or protected folder makes macOS ask the user's
/// permission and the read waits for the answer, and a download from a cloud service can
/// crawl. Neither should stop photos that are already here from being analysed.
public final class Pipeline: @unchecked Sendable {
    public enum Phase: String, Sendable {
        case idle, scanning, importing, analyzing, people, tidying, paused, waiting
    }

    public struct Status: Sendable {
        public var phase: Phase = .idle
        public var detail = ""
        public var pendingImports = 0
        public var pendingAnalysis = 0
        public var totalAssets = 0
        public var unavailable = 0
        public var errors = 0
        /// Photos analysed per minute, recently.
        public var rate: Double = 0
        public var isPaused = false

        public init() {}

        public var isWorking: Bool { [.scanning, .importing, .analyzing, .people, .tidying].contains(phase) }

        public var headline: String {
            switch phase {
            case .idle: return "Up to date"
            case .paused: return "Paused"
            case .waiting: return detail.isEmpty ? "Waiting" : detail
            case .scanning: return detail.isEmpty ? "Looking through folders…" : detail
            case .importing: return "Importing — \(pendingImports.formatted()) to go"
            case .analyzing:
                var text = "Analyzing photos — \(pendingAnalysis.formatted()) to go"
                if rate > 1 {
                    let minutes = Double(pendingAnalysis) / rate
                    text += minutes < 90 ? " (about \(max(1, Int(minutes))) min)" : " (about \(String(format: "%.1f", minutes / 60)) hours)"
                }
                if pendingImports > 0 { text += " · importing \(pendingImports.formatted()) more" }
                return text
            case .people: return "Recognizing people…"
            case .tidying: return detail.isEmpty ? "Tidying up…" : detail
            }
        }
    }

    public let library: Library
    private let faceEngine: FaceEngine?
    private let analyzer: Analyzer
    private let ingestor: Ingestor
    private let scanner: Scanner

    // Everything below is guarded by `condition`, which the lanes also use to wake each other.
    private let condition = NSCondition()
    private var thread: Thread?
    private var stopped = false
    private var paused = false
    private var scanRequested = false
    private var peopleDirty = false
    private var tidyDirty = false
    private var status = Status()
    private var scanning = false
    private var scanAgain = false
    private var scanDetail = ""
    private var storageDetail = ""
    private var storageWaiting = false
    /// False until the storage lane has looked and found nothing (more) it can do right now.
    private var storageSettled = false
    private var datesDetail = ""
    private var deferredUntil = Date.distantPast
    private var deferredIds = Set<Int64>()
    private var deferReason = ""

    // Used only by the main lane.
    private var lastScan = Date.distantPast
    private var analyzedSincePeople = 0
    private var rateWindow: [(time: Date, count: Int)] = []
    private var lockDescriptor: Int32 = -1

    /// Whether this process may read the Photos app library. Only the app can: macOS grants
    /// Photos access to an app, and asks the user through it.
    public var readsApplePhotos = false

    /// Called (on a background thread) whenever something changes.
    public var onStatus: (@Sendable (Status) -> Void)?
    /// Called when new photos or people are ready to show.
    public var onContentChanged: (@Sendable () -> Void)?

    public init(library: Library, faceEngine: FaceEngine?) {
        self.library = library
        self.faceEngine = faceEngine
        analyzer = Analyzer(library: library, faces: faceEngine)
        ingestor = Ingestor(library: library)
        scanner = Scanner(library: library)
        paused = library.boolSetting("paused", default: false)
    }

    // MARK: Control

    public func start() {
        condition.lock()
        defer { condition.unlock() }
        guard thread == nil else { return }
        stopped = false
        peopleDirty = true
        tidyDirty = true
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "Keepsake pipeline"
        thread.qualityOfService = .utility
        thread.stackSize = 4 << 20
        self.thread = thread
        thread.start()
    }

    public func stop() {
        signal { stopped = true }
    }

    public var isPaused: Bool {
        condition.lock(); defer { condition.unlock() }
        return paused
    }

    public func setPaused(_ value: Bool) {
        library.setSetting("paused", value ? "1" : "0")
        signal { paused = value }
    }

    /// Look through the folders again for new files.
    public func requestScan() { signal { scanRequested = true } }

    /// The user named or corrected someone: redo recognition soon.
    public func requestPeopleRefresh() { signal { peopleDirty = true } }

    public func requestTidy() { signal { tidyDirty = true } }

    /// Settings that affect work in progress changed.
    public func settingsChanged() {
        (ingestor.reserveBytes, ingestor.floorBytes) = Ingestor.spaceLimits(for: library)
        ingestor.evictAfterImport = library.boolSetting("evictAfterImport", default: true)
        signal { deferredUntil = .distantPast }
    }

    public var currentStatus: Status {
        condition.lock(); defer { condition.unlock() }
        return status
    }

    /// Changes shared state and wakes every lane.
    private func signal(_ change: () -> Void) {
        condition.lock()
        change()
        condition.broadcast()
        condition.unlock()
    }

    private func flags() -> (stopped: Bool, paused: Bool, scan: Bool, people: Bool, tidy: Bool) {
        condition.lock(); defer { condition.unlock() }
        return (stopped, paused, scanRequested, peopleDirty, tidyDirty)
    }

    private func sleep(_ seconds: TimeInterval) {
        condition.lock()
        if !stopped { condition.wait(until: Date().addingTimeInterval(seconds)) }
        condition.unlock()
    }

    private func count(_ sql: String) -> Int {
        ((try? library.db.read { try Int.fetchOne($0, sql: sql) }) ?? nil) ?? 0
    }

    // MARK: Main lane

    /// Only one process may work on a library at a time (the app, or the command-line tool):
    /// two would both copy the same new photo and trip over each other.
    private func acquireLibraryLock() -> Bool {
        if lockDescriptor >= 0 { return true }
        let path = library.root.appendingPathComponent("Database/pipeline.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return true }   // can't even create a lock file: don't block work over it
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            lockDescriptor = descriptor
            return true
        }
        close(descriptor)
        return false
    }

    private func loop() {
        while !acquireLibraryLock() {
            if flags().stopped { return }
            publish(.waiting, detail: "Another copy of Keepsake is already working on this library")
            sleep(20)
        }
        defer {
            if lockDescriptor >= 0 { flock(lockDescriptor, LOCK_UN); close(lockDescriptor); lockDescriptor = -1 }
        }

        let importer = Thread { [weak self] in self?.importLoop() }
        importer.name = "Keepsake import"
        importer.qualityOfService = .utility
        importer.start()

        let storage = Thread { [weak self] in self?.storageLoop() }
        storage.name = "Keepsake storage"
        storage.qualityOfService = .utility
        storage.start()

        let dates = Thread { [weak self] in self?.datesLoop() }
        dates.name = "Keepsake dates"
        dates.qualityOfService = .utility
        dates.start()

        while true {
            let f = flags()
            if f.stopped { break }
            if f.paused {
                publish(.paused)
                sleep(3600)
                continue
            }
            autoreleasepool {
                if step(f) { return }
                // Nothing for this lane to do. Say what the other lanes are up to, if anything.
                let other = laneState()
                if other.scanning {
                    publish(.scanning, detail: other.scanDetail)
                    sleep(3)
                } else if importable() > 0 {
                    publish(.importing)
                    sleep(3)
                } else if library.originalsMoved, !other.storageSettled {
                    // The storage lane is still moving originals or checking what has been uploaded.
                    publish(.tidying, detail: other.storageDetail.isEmpty ? "Checking where the originals are kept…" : other.storageDetail)
                    sleep(2)
                } else if !other.storageDetail.isEmpty {
                    publish(other.storageWaiting ? .waiting : .tidying, detail: other.storageDetail)
                    sleep(other.storageWaiting ? 60 : 4)
                } else if library.originalsMoved, OriginalsStore.waitingToMove(library: library, upTo: 1) > 0 {
                    // Everything is analysed and originals are still here: the storage lane is about to move them.
                    publish(.tidying, detail: "Moving originals to \(library.originalsURL.lastPathComponent)…")
                    sleep(3)
                } else if readsApplePhotos, !canReadApplePhotos, photosWaiting() > 0 {
                    publish(.waiting, detail: "Allow Keepsake to read Photos to import \(photosWaiting().formatted()) more (System Settings › Privacy & Security › Photos)")
                    sleep(30)
                } else if other.deferred > 0 {
                    publish(.waiting, detail: other.deferReason)
                    sleep(60)
                } else if !other.datesDetail.isEmpty {
                    publish(.tidying, detail: other.datesDetail)
                    sleep(10)
                } else {
                    publish(.idle)
                    sleep(600)
                }
            }
        }
    }

    private func laneState() -> (scanning: Bool, scanDetail: String, deferred: Int, deferReason: String, storageDetail: String, storageWaiting: Bool,
                                 storageSettled: Bool, datesDetail: String) {
        condition.lock(); defer { condition.unlock() }
        return (scanning, scanDetail, deferredIds.count, deferReason, storageDetail, storageWaiting, storageSettled, datesDetail)
    }

    /// True when items from the Photos app can be imported right now: this is the app (not the
    /// command-line tool) and the user has allowed it.
    private var canReadApplePhotos: Bool { readsApplePhotos && ApplePhotos.access == .granted }

    /// Files waiting to be imported that this process could import right now.
    private func importable() -> Int {
        let photos = canReadApplePhotos ? "" : " AND path NOT LIKE 'photos://%'"
        let pending = count("SELECT COUNT(*) FROM sourceFile WHERE status = 'pending'\(photos)")
        condition.lock(); defer { condition.unlock() }
        return max(0, pending - deferredIds.count)
    }

    private func photosWaiting() -> Int {
        count("SELECT COUNT(*) FROM sourceFile WHERE status = 'pending' AND path LIKE 'photos://%'")
    }

    /// Does one slice of the most important outstanding work. Returns false when there is none.
    private func step(_ f: (stopped: Bool, paused: Bool, scan: Bool, people: Bool, tidy: Bool)) -> Bool {
        // Start a scan when asked, and every few hours.
        if f.scan || Date().timeIntervalSince(lastScan) > 6 * 3600 {
            signal { scanRequested = false }
            lastScan = Date()
            startScan()
        }

        // Analyse
        let waiting = count("SELECT COUNT(*) FROM asset WHERE analysisVersion < \(Analyzer.version)")
        if waiting > 0 {
            if onBatteryAndShouldWait() {
                publish(.waiting, detail: "On battery — \(waiting.formatted()) photos will be analyzed when plugged in")
                sleep(60)
                return true
            }
            let ids = (try? library.db.read {
                try Int64.fetchAll($0, sql: "SELECT id FROM asset WHERE analysisVersion < ? ORDER BY takenAt DESC LIMIT 48", arguments: [Analyzer.version])
            }) ?? []
            publish(.analyzing)
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = workerCount()
            queue.qualityOfService = .utility
            for id in ids { queue.addOperation { [analyzer] in analyzer.analyze(assetId: id) } }
            queue.waitUntilAllOperationsAreFinished()
            recordRate(ids.count)
            analyzedSincePeople += ids.count
            onContentChanged?()
            // Refresh people every so often during a long run, and once more when everything is in.
            let caughtUp = waiting <= ids.count && importable() == 0
            if analyzedSincePeople >= 600 || caughtUp { signal { peopleDirty = true } }
            if analyzedSincePeople < 600 && !caughtUp { return true }
        }

        // People
        if flags().people {
            signal { peopleDirty = false }
            analyzedSincePeople = 0
            publish(.people)
            _ = try? PersonMatcher.run(library: library)
            _ = try? FaceClustering.recluster(library: library)
            _ = try? PersonMatcher.run(library: library)
            onContentChanged?()
            return true
        }

        // Housekeeping
        if flags().tidy {
            signal { tidyDirty = false }
            publish(.tidying, detail: "Looking for look-alike photos…")
            _ = try? NearDuplicates.regroup(library: library)
            _ = try? PlaceEnrichment.inferFromNeighbours(library: library)
            onContentChanged?()
            return true
        }
        if library.boolSetting("useAppleGeocoder", default: false) {
            let geocoder = AppleGeocoder(library: library)
            do {
                if try geocoder.enrichNext() {
                    publish(.tidying, detail: "Looking up place names…")
                    sleep(1.6)   // Apple asks for gentle use of this service
                    return true
                }
            } catch {
                publish(.waiting, detail: "Place lookups paused for a minute")
                sleep(70)
                return true
            }
        }
        return false
    }

    // MARK: Import lane

    private func importLoop() {
        while true {
            let f = flags()
            if f.stopped { break }
            if f.paused {
                sleep(5)
                continue
            }
            let worked: Bool = autoreleasepool { importBatch() }
            if !worked { sleep(30) }
        }
    }

    /// Imports up to 60 waiting files. Returns false when there was nothing it could import.
    private func importBatch() -> Bool {
        condition.lock()
        if Date() >= deferredUntil, !deferredIds.isEmpty { deferredIds.removeAll() }
        let setAside = deferredIds
        condition.unlock()

        let pending = (try? library.db.read {
            try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending' ORDER BY id LIMIT ?", arguments: [60 + min(setAside.count, 20_000)])
        }) ?? []
        let photosAllowed = canReadApplePhotos
        var files = Array(pending.filter { !setAside.contains($0.id ?? 0) && (photosAllowed || !ApplePhotos.isPhotosPath($0.path)) }.prefix(60))
        if files.isEmpty, !photosAllowed {
            // Photos items waiting on permission can sit in front of everything else; look past them.
            files = (try? library.db.read {
                try SourceFile.fetchAll($0, sql: "SELECT * FROM sourceFile WHERE status = 'pending' AND path NOT LIKE 'photos://%' ORDER BY id LIMIT ?", arguments: [60 + min(setAside.count, 20_000)])
            })?.filter { !setAside.contains($0.id ?? 0) }.prefix(60).map { $0 } ?? []
        }
        guard !files.isEmpty else { return false }

        var imported = 0
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        for file in files {
            queue.addOperation { [self] in
                let outcome = ingestor.ingest(file)
                switch outcome {
                case .imported:
                    lock.lock(); imported += 1; lock.unlock()
                case .deferred(let why):
                    // Can't be brought in right now (not enough free disk, or a cloud service isn't answering).
                    // Set it aside and try again in a couple of minutes.
                    condition.lock()
                    deferredIds.insert(file.id ?? 0)
                    deferReason = why
                    deferredUntil = Date().addingTimeInterval(120)
                    condition.unlock()
                default: break
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        if imported > 0 { onContentChanged?() }
        signal { tidyDirty = true }   // also wakes the main lane to analyse what just arrived
        return true
    }

    // MARK: Dates lane

    /// Looks over each photo that has no date of its own, once, for a date printed on it. Photos
    /// arriving now are looked at while being analysed; this catches the ones from before. It has
    /// its own lane because their originals may have to come back from a cloud drive first.
    private func datesLoop() {
        var failures = 0
        var sinceRefresh = 0
        while true {
            let f = flags()
            if f.stopped { break }
            if f.paused || onBatteryAndShouldWait() {
                setDatesDetail("")
                sleep(60)
                continue
            }
            // Fetching an online-only original takes room; when space is short, imports come first.
            if library.originalsInCloud, library.freeSpaceNow() < ingestor.floorBytes + 2_000_000_000 {
                setDatesDetail("")
                sleep(300)
                continue
            }
            let waiting = PrintedDates.waiting(library: library)
            guard waiting > 0 else {
                setDatesDetail("")
                if sinceRefresh > 0 { sinceRefresh = 0; onContentChanged?() }
                sleep(600)
                continue
            }
            setDatesDetail("Looking for dates printed on photos — \(waiting.formatted()) to go")
            let result = autoreleasepool { PrintedDates.checkNext(library: library, limit: 12) }
            guard let result, result.looked > 0 else {
                // An original couldn't be fetched; the cloud drive may be offline. Back off.
                failures += 1
                setDatesDetail("")
                sleep(min(3600, 120 * Double(failures)))
                continue
            }
            failures = 0
            sinceRefresh += result.dated
            if sinceRefresh >= 25 { sinceRefresh = 0; onContentChanged?() }
        }
    }

    private func setDatesDetail(_ detail: String) {
        condition.lock()
        datesDetail = detail
        condition.unlock()
    }

    // MARK: Storage lane

    /// Looks after originals that are kept outside the library folder. It has its own lane
    /// because it works inside a cloud drive's folder, which can be slow, offline, or waiting
    /// on the user's permission.
    private func storageLoop() {
        while true {
            let f = flags()
            if f.stopped { break }
            if f.paused {
                sleep(5)
                continue
            }
            let worked: Bool = autoreleasepool { storageStep() }
            condition.lock()
            storageSettled = !worked
            condition.broadcast()
            condition.unlock()
            if !worked { sleep(60) }
        }
    }

    private func setStorage(_ detail: String, waiting: Bool = false) {
        condition.lock()
        let changed = storageDetail != detail
        storageDetail = detail
        storageWaiting = waiting
        if changed { condition.broadcast() }
        condition.unlock()
    }

    private func storageStep() -> Bool {
        guard library.originalsMoved else {
            setStorage("")
            return false
        }
        // Move analysed originals to their new home…
        let waiting = OriginalsStore.waitingToMove(library: library, upTo: 50_000)
        if waiting > 0 {
            let result = OriginalsStore.relocateNext(library: library, limit: 40)
            if result.moved > 0 {
                setStorage("Moving originals to \(library.originalsURL.lastPathComponent) — \(max(0, waiting - result.moved).formatted()) to go")
                return true
            }
            if result.failed == 0, let budget = OriginalsStore.budget(library: library),
               count("SELECT COUNT(*) FROM asset WHERE analysisVersion < \(Analyzer.version)") == 0 {
                // Nothing moved, nothing failed, nothing left to analyse: what remains doesn't fit in the space the user allowed.
                if library.originalsInCloud, OriginalsStore.releaseUploaded(library: library).released > 0 { return true }
                setStorage("The \(Int(Double(budget) / 1e9)) GB allowed in \(library.originalsURL.deletingLastPathComponent().lastPathComponent) is used up — \(waiting.formatted()) originals stay on this Mac. Raise it in Settings › Library.", waiting: true)
                return false
            }
            if result.failed > 0 {
                // The other place can't be written to right now (drive unplugged, cloud app closed, no permission yet).
                setStorage("Can't reach \(library.originalsURL.lastPathComponent) to move originals there — will keep trying", waiting: true)
                return false
            }
        }
        // …and, in a cloud drive, hand this Mac's copies back once they are safely uploaded.
        if library.originalsInCloud {
            let result = OriginalsStore.releaseUploaded(library: library)
            if result.released > 0 {
                setStorage("Freed space: \(result.released.formatted()) originals are safely in the cloud")
                onContentChanged?()
                return true
            }
            if result.uploading > 0 {
                setStorage("Waiting for the cloud drive to finish uploading \(result.uploading.formatted()) originals", waiting: true)
                return false
            }
        }
        setStorage("")
        return false
    }

    // MARK: Scan lane

    private func startScan() {
        condition.lock()
        if scanning {
            scanAgain = true   // a folder was added mid-scan: go round once more afterwards
            condition.unlock()
            return
        }
        scanning = true
        scanDetail = "Looking through folders…"
        condition.unlock()
        let thread = Thread { [weak self] in
            while let self {
                self.runScan()
                self.condition.lock()
                let again = self.scanAgain && !self.stopped
                self.scanAgain = false
                if !again { self.scanning = false }
                self.condition.broadcast()
                self.condition.unlock()
                if !again { break }
            }
        }
        thread.name = "Keepsake folder scan"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// True for places macOS guards with a permission question (cloud drives, Desktop, Documents, other disks…).
    static func needsPermission(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        return ApplePhotos.isPhotosPath(path) || path.hasPrefix(home + "/Library/CloudStorage/") || path.hasPrefix(home + "/Desktop") || path.hasPrefix(home + "/Documents")
            || path.hasPrefix(home + "/Downloads") || path.hasPrefix("/Volumes/") || path.contains(".photoslibrary")
    }

    /// Which permission question a source sits behind, if any: sources sharing one are scanned
    /// together, and each group gets its own thread so one unanswered question holds up nothing else.
    static func permissionGroup(_ path: String) -> String? {
        guard needsPermission(path) else { return nil }
        if ApplePhotos.isPhotosPath(path) { return "photos" }
        let parts = path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "CloudStorage"), i + 1 < parts.count { return "cloud:" + parts[i + 1] }
        if parts.first == "Volumes", parts.count > 1 { return "volume:" + parts[1] }
        return "folder:" + parts.prefix(3).joined(separator: "/")
    }

    private func runScan() {
        let sources = (try? library.db.read { try Source.fetchAll($0, sql: "SELECT * FROM source WHERE enabled ORDER BY id") }) ?? []
        // Folders that can be read straight away go first, one after another.
        for source in sources where Self.permissionGroup(source.path) == nil {
            scanOne(source)
        }
        // The rest wait on the user's say-so; each permission group runs on its own.
        let guarded = Dictionary(grouping: sources.filter { Self.permissionGroup($0.path) != nil }) { Self.permissionGroup($0.path) ?? "" }
        let group = DispatchGroup()
        for (name, members) in guarded {
            group.enter()
            let thread = Thread { [weak self] in
                for source in members { self?.scanOne(source) }
                group.leave()
            }
            thread.name = "Keepsake scan \(name)"
            thread.qualityOfService = .utility
            thread.start()
        }
        group.wait()
    }

    private func scanOne(_ source: Source) {
        if flags().stopped { return }
        if source.isApplePhotos && !readsApplePhotos { return }
        signal { scanDetail = "Looking through \(source.name)…" }
        _ = try? scanner.scan(source, isCancelled: { [weak self] in self?.flags().stopped ?? true }, progress: { [weak self] count in
            // Waking the other lanes lets importing start on what has been found so far.
            self?.signal { self?.scanDetail = "Looking through \(source.name)… \(count.formatted()) found" }
        })
    }

    // MARK: Pacing

    private func workerCount() -> Int {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return 1 }
        let setting = Int(library.setting("workers") ?? "") ?? 0
        if setting > 0 { return setting }
        return max(2, ProcessInfo.processInfo.activeProcessorCount / 2 - 1)
    }

    private func onBatteryAndShouldWait() -> Bool {
        guard library.boolSetting("pauseOnBattery", default: true) else { return false }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        return type == kIOPMBatteryPowerKey
    }

    private func recordRate(_ count: Int) {
        let now = Date()
        rateWindow.append((now, count))
        rateWindow.removeAll { now.timeIntervalSince($0.time) > 300 }
    }

    /// Publishes what the pipeline is doing. Called from the main lane only.
    private func publish(_ phase: Phase, detail: String = "") {
        var next = Status()
        next.phase = phase
        next.detail = detail
        next.isPaused = phase == .paused
        if let counts = try? library.db.read({ db -> (Int, Int, Int, Int, Int) in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sourceFile WHERE status = 'pending'") ?? 0,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE analysisVersion < ?", arguments: [Analyzer.version]) ?? 0,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset") ?? 0,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sourceFile WHERE status = 'unavailable'") ?? 0,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sourceFile WHERE status = 'error'") ?? 0)
        }) {
            (next.pendingImports, next.pendingAnalysis, next.totalAssets, next.unavailable, next.errors) = counts
        }
        if let first = rateWindow.first, rateWindow.count > 1 {
            let elapsed = Date().timeIntervalSince(first.time)
            let done = rateWindow.dropFirst().reduce(0) { $0 + $1.count }
            if elapsed > 5 { next.rate = Double(done) / elapsed * 60 }
        }
        condition.lock()
        status = next
        condition.unlock()
        onStatus?(next)
    }
}
