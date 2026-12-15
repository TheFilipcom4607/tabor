import CloudKit
import Foundation
import SwiftData

/// Syncs catch photos and die-cut stickers as CloudKit assets in a private custom zone
/// (`tabor.media`), keeping files in `Application Support/Photos/` so `ThumbStore`,
/// `StorageUsage`, `BackupService`, and offline reads work unchanged.
///
/// Stickers and fallback photos (catches without a sticker) download eagerly; full catch
/// photos download on demand when viewed or exported. Nothing uploads before HEIC compaction.
@MainActor @Observable
final class MediaSync {
    static let shared = MediaSync()
    nonisolated static let syncPhotosKey = "syncPhotos"
    nonisolated static let zoneID = CKRecordZone.ID(zoneName: "tabor.media", ownerName: CKCurrentUserDefaultName)
    nonisolated static let recordType = "MediaAsset"

    private(set) var revision = 0
    private(set) var active = false
    private(set) var pendingUploads = 0
    private(set) var pendingDownloads = 0
    private(set) var fetching: Set<String> = []
    private(set) var unavailable: Set<String> = []

    @ObservationIgnored private var inFlightCounts: [String: Int] = [:]
    @ObservationIgnored private var activeCompactions = 0
    @ObservationIgnored private var activeImports = 0
    @ObservationIgnored var inFlightCompaction: Set<String> { Set(inFlightCounts.keys) }
    @ObservationIgnored var uncompactable: Set<String> { state.uncompactable }
    @ObservationIgnored var uploaded: Set<String> { state.uploaded }

    private struct State: Codable {
        var uploaded: Set<String> = []
        var pendingDeletes: Set<String> = []
        var uncompactable: Set<String> = []
        var userRecordName: String?
        var pendingZoneWipe: Bool = false

        init(uploaded: Set<String> = [], pendingDeletes: Set<String> = [], uncompactable: Set<String> = [],
             userRecordName: String? = nil, pendingZoneWipe: Bool = false) {
            self.uploaded = uploaded
            self.pendingDeletes = pendingDeletes
            self.uncompactable = uncompactable
            self.userRecordName = userRecordName
            self.pendingZoneWipe = pendingZoneWipe
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uploaded = try c.decodeIfPresent(Set<String>.self, forKey: .uploaded) ?? []
            pendingDeletes = try c.decodeIfPresent(Set<String>.self, forKey: .pendingDeletes) ?? []
            uncompactable = try c.decodeIfPresent(Set<String>.self, forKey: .uncompactable) ?? []
            userRecordName = try c.decodeIfPresent(String.self, forKey: .userRecordName)
            pendingZoneWipe = try c.decodeIfPresent(Bool.self, forKey: .pendingZoneWipe) ?? false
        }
    }

    @ObservationIgnored private var state = State()
    @ObservationIgnored private var unavailableAt: [String: Date] = [:]
    @ObservationIgnored private var missingRemote: [String: Date] = [:]
    @ObservationIgnored private var inFlightOnDemand: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncToken = UUID()
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private var zoneReady = false

    private static let uploadLimitCount = 15
    private static let uploadLimitBytes = 8 * 1024 * 1024

    private static let stateURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("cloud-media.json")
    }()

    var syncPhotos: Bool {
        UserDefaults.standard.object(forKey: Self.syncPhotosKey) as? Bool ?? true
    }

    private init() {}

    func start() {
        loadState()
    }

    func beginCompaction(_ files: [String]) {
        activeCompactions += 1
        for file in Set(files) { inFlightCounts[file, default: 0] += 1 }
    }

    func endCompaction(_ files: [String]) {
        activeCompactions = max(0, activeCompactions - 1)
        for file in Set(files) {
            let next = (inFlightCounts[file] ?? 0) - 1
            if next > 0 { inFlightCounts[file] = next } else { inFlightCounts.removeValue(forKey: file) }
        }
    }

    func beginImport() {
        activeImports += 1
    }

    func endImport() {
        activeImports = max(0, activeImports - 1)
    }

    func markUncompactable(_ file: String) {
        guard state.uncompactable.insert(file).inserted else { return }
        saveState()
    }

    func isUnavailable(_ file: String) -> Bool {
        unavailable.contains(file)
    }

    private func markUnavailable(_ file: String, now: Date = Date()) {
        unavailable.insert(file)
        unavailableAt[file] = now
        missingRemote[file] = now
    }

    private func clearUnavailable(_ file: String) {
        unavailable.remove(file)
        unavailableAt.removeValue(forKey: file)
        missingRemote.removeValue(forKey: file)
    }

    private func pruneMissingCache(now: Date = Date()) {
        missingRemote = missingRemote.filter { now.timeIntervalSince($0.value) < 60 }
        let expired = unavailableAt.filter { now.timeIntervalSince($0.value) >= 60 }.map(\.key)
        for file in expired {
            unavailable.remove(file)
            unavailableAt.removeValue(forKey: file)
        }
    }

    func clearMissingCache() {
        missingRemote.removeAll()
        unavailable.removeAll()
        unavailableAt.removeAll()
    }

    func accountChanged() {
        zoneReady = false
        clearMissingCache()
    }

    /// Resets the uploaded set only if the user switched to a different iCloud account.
    @discardableResult
    func updateAccountUser(_ recordName: String?) -> Bool {
        guard let recordName, !recordName.isEmpty else { return false }
        var switched = false
        if let previous = state.userRecordName, previous != recordName {
            state.uploaded.removeAll()
            state.pendingDeletes.removeAll()
            state.pendingZoneWipe = false
            zoneReady = false
            switched = true
        }
        if state.userRecordName != recordName {
            state.userRecordName = recordName
            saveState()
        }
        return switched
    }

    func deleteRemote(_ files: [String]) {
        let valid = files.filter(BackupService.isPlainName)
        guard !valid.isEmpty else { return }
        state.uploaded.subtract(valid)
        state.pendingDeletes.formUnion(valid)
        state.uncompactable.subtract(valid)
        saveState()
        reconcile()
    }

    func wipeRemote() {
        syncTask?.cancel()
        syncTask = nil
        syncToken = UUID()
        needsAnotherPass = false
        active = false
        pendingUploads = 0
        pendingDownloads = 0
        zoneReady = false
        clearMissingCache()
        state = State(userRecordName: state.userRecordName, pendingZoneWipe: TaborStore.syncs)
        saveState()
        reconcile()
    }

    func isFetching(_ file: String) -> Bool {
        fetching.contains(file)
    }

    func reconcile() {
        guard TaborStore.syncs, CloudSync.shared.account == .available else { return }
        if syncTask != nil {
            needsAnotherPass = true
            return
        }
        let token = UUID()
        syncToken = token
        syncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.needsAnotherPass = false
                await self.runPass(token: token)
            } while self.needsAnotherPass && !Task.isCancelled && self.syncToken == token
            if self.syncToken == token {
                self.syncTask = nil
            }
        }
    }

    /// Downloads one photo or sticker on demand (used when viewing a vehicle page or sharing).
    @discardableResult
    func ensure(_ file: String) async -> Bool {
        if PhotoStore.exists(file) { return true }
        pruneMissingCache()
        if unavailable.contains(file) { return false }
        guard TaborStore.syncs, CloudSync.shared.account == .available, BackupService.isPlainName(file) else {
            return false
        }
        if let existing = inFlightOnDemand[file] {
            return await existing.value
        }

        fetching.insert(file)
        let containerId = CloudSync.containerId
        let recordID = CKRecord.ID(recordName: file, zoneID: Self.zoneID)
        let task = Task<Bool, Never>(priority: .userInitiated) {
            let db = CKContainer(identifier: containerId).privateCloudDatabase
            do {
                let record = try await db.record(for: recordID)
                guard let assetURL = (record["asset"] as? CKAsset)?.fileURL else { return false }
                let wrote = await Task.detached(priority: .userInitiated) {
                    Self.copyAsset(from: assetURL, name: file)
                }.value
                return wrote
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                await MainActor.run {
                    if error.code == .zoneNotFound { self.zoneReady = false }
                    self.markUnavailable(file)
                }
                return false
            } catch {
                return false
            }
        }
        inFlightOnDemand[file] = task
        let ok = await task.value
        fetching.remove(file)
        inFlightOnDemand.removeValue(forKey: file)

        if ok {
            state.uploaded.insert(file)
            clearUnavailable(file)
            saveState()
            revision += 1
        }
        return ok
    }

    /// Fetches all missing files before exporting a backup ZIP from a second device.
    func fetchAll(_ files: [String]) async {
        let missing = Array(Set(files.filter { BackupService.isPlainName($0) && !PhotoStore.exists($0) })).sorted()
        guard !missing.isEmpty, TaborStore.syncs, CloudSync.shared.account == .available else { return }
        let db = CKContainer(identifier: CloudSync.containerId).privateCloudDatabase
        var downloadedAny = false
        var offset = 0
        while offset < missing.count {
            let batch = Array(missing[offset..<min(offset + 25, missing.count)])
            offset += 25
            let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID) }
            do {
                let results = try await db.records(for: ids, desiredKeys: ["asset"])
                var batchWrites = 0
                for (id, result) in results {
                    let name = id.recordName
                    if case .success(let record) = result,
                       let assetURL = (record["asset"] as? CKAsset)?.fileURL {
                        let wrote = await Task.detached(priority: .userInitiated) {
                            Self.copyAsset(from: assetURL, name: name)
                        }.value
                        if wrote {
                            state.uploaded.insert(name)
                            clearUnavailable(name)
                            batchWrites += 1
                        }
                    }
                }
                if batchWrites > 0 { downloadedAny = true }
            } catch {
                break
            }
        }
        if downloadedAny {
            saveState()
            revision += 1
        }
    }

    // MARK: - Reconcile pass

    private func runPass(token: UUID) async {
        guard TaborStore.syncs, CloudSync.shared.account == .available, !Task.isCancelled, syncToken == token else {
            return
        }
        let db = CKContainer(identifier: CloudSync.containerId).privateCloudDatabase

        if state.pendingZoneWipe {
            active = true
            do {
                _ = try await db.deleteRecordZone(withID: Self.zoneID)
                guard !Task.isCancelled, syncToken == token else { return }
                state.pendingZoneWipe = false
                zoneReady = false
                saveState()
            } catch let error as CKError where error.code == .zoneNotFound {
                guard !Task.isCancelled, syncToken == token else { return }
                state.pendingZoneWipe = false
                zoneReady = false
                saveState()
            } catch {
                guard !Task.isCancelled, syncToken == token else { return }
                if CloudSync.isQuotaExceeded(error) { CloudSync.shared.reportMediaQuotaFull(true) }
                CloudSync.shared.reportMediaFailure()
                active = false
                return
            }
        }

        let context = ModelContext(TaborStore.container)
        var descriptor = FetchDescriptor<Sighting>()
        descriptor.propertiesToFetch = [\.stickerFile, \.photoFile]
        let sightings: [Sighting]
        do {
            sightings = try context.fetch(descriptor)
        } catch {
            if syncToken == token { active = false }
            return
        }

        var stickers = Set<String>()
        var photos = Set<String>()
        var fallbackPhotos = Set<String>()
        for s in sightings {
            if let sticker = s.stickerFile { stickers.insert(sticker) }
            if let photo = s.photoFile {
                photos.insert(photo)
                if s.stickerFile == nil { fallbackPhotos.insert(photo) }
            }
        }

        let skipInspection = state.uploaded.union(state.uncompactable)
        let (localFiles, fileDates, uncompactedFiles) = await Task.detached(priority: .utility) {
            Self.scanLocalFiles(skipCompactionCheck: skipInspection)
        }.value
        guard !Task.isCancelled, syncToken == token else {
            if syncToken == token { active = false }
            return
        }

        let now = Date()
        pruneMissingCache(now: now)
        let suppressSweep = activeCompactions > 0 || activeImports > 0

        let input = MediaSyncInput(
            stickers: stickers,
            photos: photos,
            fallbackPhotos: fallbackPhotos,
            localFiles: localFiles,
            uploadedFiles: state.uploaded,
            missingRemoteFiles: Set(missingRemote.keys),
            pendingDeletes: state.pendingDeletes,
            inFlightCompaction: inFlightCompaction,
            uncompactedFiles: uncompactedFiles,
            uncompactablePhotos: state.uncompactable,
            uncompactableStickers: state.uncompactable,
            protectedLocalFiles: SightingUndo.protectedFiles.union(inFlightCompaction),
            suppressOrphanSweep: suppressSweep,
            syncPhotos: syncPhotos
        )
        let work = MediaSyncPlan.plan(input)

        // Sweep unreferenced local orphans older than 30 s so brand-new shots aren't touched.
        if !suppressSweep, activeCompactions == 0, activeImports == 0, !work.localOrphans.isEmpty {
            var sweptAny = false
            for orphan in work.localOrphans {
                guard !SightingUndo.protectedFiles.contains(orphan),
                      !inFlightCompaction.contains(orphan),
                      let date = fileDates[orphan],
                      now.timeIntervalSince(date) >= 30 else { continue }
                PhotoStore.delete(orphan)
                state.uncompactable.remove(orphan)
                state.uploaded.remove(orphan)
                sweptAny = true
            }
            if sweptAny { saveState() }
        }

        if work.toDeleteRemote.isEmpty && work.toDownload.isEmpty && work.toUpload.isEmpty {
            if syncToken == token {
                active = false
                pendingDownloads = 0
                pendingUploads = 0
                CloudSync.shared.reportMediaIdle()
            }
            return
        }

        pendingDownloads = work.toDownload.count
        pendingUploads = work.toUpload.count
        active = true
        defer {
            if self.syncToken == token {
                active = false
                pendingDownloads = 0
                pendingUploads = 0
            }
        }

        switch await ensureZone(in: db) {
        case .ready: break
        case .quotaFull:
            guard !Task.isCancelled, syncToken == token else { return }
            CloudSync.shared.reportMediaQuotaFull(true)
            CloudSync.shared.reportMediaFailure()
            return
        case .failed:
            guard !Task.isCancelled, syncToken == token else { return }
            CloudSync.shared.reportMediaFailure()
            return
        }

        var hadError = false

        // 1. Remote deletes
        if !work.toDeleteRemote.isEmpty {
            var offset = 0
            while offset < work.toDeleteRemote.count && !Task.isCancelled && syncToken == token {
                let batch = Array(work.toDeleteRemote[offset..<min(offset + 50, work.toDeleteRemote.count)])
                offset += 50
                let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID) }
                do {
                    let (_, deleteResults) = try await db.modifyRecords(saving: [], deleting: ids, atomically: false)
                    for (id, result) in deleteResults {
                        switch result {
                        case .success:
                            state.pendingDeletes.remove(id.recordName)
                        case .failure(let error):
                            if let ck = error as? CKError, ck.code == .unknownItem || ck.code == .zoneNotFound {
                                if ck.code == .zoneNotFound { zoneReady = false }
                                state.pendingDeletes.remove(id.recordName)
                            } else {
                                hadError = true
                            }
                        }
                    }
                    saveState()
                } catch {
                    if let ck = error as? CKError, ck.code == .zoneNotFound {
                        zoneReady = false
                        state.pendingDeletes.subtract(batch)
                        saveState()
                    } else {
                        hadError = true
                        break
                    }
                }
            }
        }

        // 2. Eager downloads (stickers + fallback photos)
        if !work.toDownload.isEmpty && !Task.isCancelled && syncToken == token {
            var offset = 0
            while offset < work.toDownload.count && !Task.isCancelled && syncToken == token {
                let batch = Array(work.toDownload[offset..<min(offset + 25, work.toDownload.count)])
                offset += 25
                let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID) }
                do {
                    let results = try await db.records(for: ids, desiredKeys: ["asset"])
                    var batchWrites = 0
                    for (id, result) in results {
                        let name = id.recordName
                        switch result {
                        case .success(let record):
                            if let assetURL = (record["asset"] as? CKAsset)?.fileURL {
                                let wrote = await Task.detached(priority: .utility) {
                                    Self.copyAsset(from: assetURL, name: name)
                                }.value
                                if wrote {
                                    state.uploaded.insert(name)
                                    clearUnavailable(name)
                                    batchWrites += 1
                                }
                            }
                        case .failure(let error):
                            if let ck = error as? CKError, ck.code == .unknownItem || ck.code == .zoneNotFound {
                                if ck.code == .zoneNotFound { zoneReady = false }
                                markUnavailable(name)
                            } else {
                                hadError = true
                            }
                        }
                    }
                    pendingDownloads = max(0, work.toDownload.count - offset)
                    if batchWrites > 0 {
                        saveState()
                        revision += 1
                    }
                } catch {
                    if let ck = error as? CKError, ck.code == .zoneNotFound { zoneReady = false }
                    hadError = true
                    break
                }
            }
        }

        // 3. Uploads (stickers first, then photos if enabled)
        if !work.toUpload.isEmpty && !Task.isCancelled && syncToken == token {
            var index = 0
            while index < work.toUpload.count && !Task.isCancelled && syncToken == token {
                guard CloudSync.shared.account == .available else { break }
                var records: [CKRecord] = []
                var batchBytes = 0
                var consumed = 0
                while index + consumed < work.toUpload.count && records.count < Self.uploadLimitCount {
                    let item = work.toUpload[index + consumed]
                    if item.kind == .photo && !syncPhotos {
                        consumed += 1
                        continue
                    }
                    guard !inFlightCompaction.contains(item.name),
                          let made = Self.makeRecord(for: item) else {
                        consumed += 1
                        continue
                    }
                    if !records.isEmpty && batchBytes + made.bytes > Self.uploadLimitBytes { break }
                    records.append(made.record)
                    batchBytes += made.bytes
                    consumed += 1
                }
                index += consumed
                guard !records.isEmpty else {
                    pendingUploads = max(0, work.toUpload.count - index)
                    continue
                }

                let outcome = await uploadBatch(records, in: db)
                saveState()
                pendingUploads = max(0, work.toUpload.count - index)
                if outcome.quotaHit {
                    CloudSync.shared.reportMediaQuotaFull(true)
                    hadError = true
                    break
                } else if !outcome.transientHit {
                    CloudSync.shared.reportMediaQuotaFull(false)
                }
                if outcome.transientHit {
                    hadError = true
                    break
                }
            }
        }

        guard !Task.isCancelled, syncToken == token else { return }
        if hadError {
            CloudSync.shared.reportMediaFailure()
        } else {
            CloudSync.shared.reportMediaSynced(Date())
        }
    }

    private func uploadBatch(_ records: [CKRecord], in db: CKDatabase) async -> (quotaHit: Bool, transientHit: Bool) {
        do {
            let (saveResults, _) = try await db.modifyRecords(
                saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
            )
            var quotaHit = false
            var transientHit = false
            for (id, result) in saveResults {
                switch result {
                case .success:
                    state.uploaded.insert(id.recordName)
                case .failure(let error):
                    if CloudSync.isQuotaExceeded(error) {
                        quotaHit = true
                    } else if let ck = error as? CKError {
                        switch ck.code {
                        case .serverRecordChanged:
                            // UUID-named assets are immutable: already on the server.
                            state.uploaded.insert(id.recordName)
                        case .zoneNotFound:
                            zoneReady = false
                            transientHit = true
                        default:
                            transientHit = true
                        }
                    } else {
                        transientHit = true
                    }
                }
            }
            return (quotaHit, transientHit)
        } catch let error as CKError where error.code == .limitExceeded && records.count > 1 {
            var quotaHit = false
            var transientHit = false
            for record in records {
                let single = await uploadBatch([record], in: db)
                if single.quotaHit { quotaHit = true; break }
                if single.transientHit { transientHit = true; break }
            }
            return (quotaHit, transientHit)
        } catch {
            let quotaHit = CloudSync.isQuotaExceeded(error)
            if let ck = error as? CKError, ck.code == .zoneNotFound { zoneReady = false }
            return (quotaHit, true)
        }
    }

    private enum ZoneResult { case ready, quotaFull, failed }

    private func ensureZone(in db: CKDatabase) async -> ZoneResult {
        if zoneReady { return .ready }
        do {
            _ = try await db.save(CKRecordZone(zoneID: Self.zoneID))
            zoneReady = true
            return .ready
        } catch {
            return CloudSync.isQuotaExceeded(error) ? .quotaFull : .failed
        }
    }

    // MARK: - File helpers & state persistence

    nonisolated private static func makeRecord(for item: MediaSyncWork.UploadItem) -> (record: CKRecord, bytes: Int)? {
        guard BackupService.isPlainName(item.name), PhotoStore.exists(item.name) else { return nil }
        let url = PhotoStore.url(item.name)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: item.name, zoneID: zoneID))
        record["asset"] = CKAsset(fileURL: url)
        record["kind"] = item.kind.rawValue
        record["bytes"] = Int64(size) as NSNumber
        return (record, size)
    }

    nonisolated private static func copyAsset(from assetURL: URL, name: String) -> Bool {
        guard BackupService.isPlainName(name) else { return false }
        if PhotoStore.exists(name) { return true }
        guard let data = try? Data(contentsOf: assetURL) else { return false }
        do {
            try PhotoStore.write(data, name: name)
            return true
        } catch {
            return false
        }
    }

    nonisolated private static func scanLocalFiles(skipCompactionCheck: Set<String>) -> (Set<String>, [String: Date], Set<String>) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: PhotoStore.folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        var names = Set<String>()
        var dates: [String: Date] = [:]
        var uncompacted = Set<String>()
        for url in urls {
            let name = url.lastPathComponent
            guard BackupService.isPlainName(name),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            names.insert(name)
            if let date = values.contentModificationDate ?? values.creationDate {
                dates[name] = date
            }
            if name.lowercased().hasSuffix(".heic"),
               !skipCompactionCheck.contains(name),
               PhotoStore.needsPhotoCompaction(name) {
                uncompacted.insert(name)
            }
        }
        return (names, dates, uncompacted)
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: Self.stateURL),
              let decoded = try? JSONDecoder().decode(State.self, from: data) else { return }
        state = decoded
    }

    private func saveState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: Self.stateURL, options: .atomic)
    }
}
