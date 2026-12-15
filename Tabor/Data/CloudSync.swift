import CloudKit
import CoreData
import SwiftData

/// Watches iCloud sync of the book for Settings, dedupes merged records, and keeps
/// `MediaSync` moving alongside SwiftData's CloudKit container.
@MainActor @Observable
final class CloudSync {
    static let shared = CloudSync()
    static let containerId = "iCloud.com.filipmanikowski.tabor"

    enum State: Equatable {
        case checking
        /// The store couldn't open with CloudKit; the book is on this phone only.
        case local
        case signedOut
        /// Signed in, but iCloud can't be used now (restricted, or turned off for TABOR).
        case unavailable
        case syncing
        case synced(Date)
        case full
        case failed

        /// Whether the book is in iCloud (or on its way), so it would survive a reinstall.
        var carriesBook: Bool {
            switch self {
            case .syncing, .synced, .failed: true
            default: false
            }
        }
    }

    private(set) var account: CKAccountStatus = .couldNotDetermine
    /// Setups, imports and exports under way. Each event is posted when it starts and again
    /// when it ends, under the same id.
    private(set) var running: Set<UUID> = []
    private(set) var lastSynced: Date?
    private(set) var quotaFull = false
    private(set) var lastFailed = false
    private(set) var mediaQuotaFull = false
    private(set) var mediaFailed = false
    private var tidy: Task<Void, Never>?
    private var started = false

    var state: State {
        guard TaborStore.syncs else { return .local }
        switch account {
        case .couldNotDetermine: return .checking
        case .noAccount: return .signedOut
        case .restricted, .temporarilyUnavailable: return .unavailable
        default: break
        }
        if quotaFull || mediaQuotaFull { return .full }
        if !running.isEmpty || MediaSync.shared.active { return .syncing }
        if lastFailed || mediaFailed { return .failed }
        return lastSynced.map(State.synced) ?? .syncing
    }

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main) { note in
            let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
            MainActor.assumeIsolated { if let event { self.handle(event) } }
        }
        center.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.changed() }
        }
        center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.quotaFull = false
                self.lastFailed = false
                self.mediaQuotaFull = false
                self.mediaFailed = false
                MediaSync.shared.accountChanged()
                self.checkAccount()
            }
        }
        _ = TaborStore.container
        MediaSync.shared.start()
        checkAccount()
    }

    func foregrounded() {
        checkAccount()
    }

    func reportMediaQuotaFull(_ full: Bool) {
        mediaQuotaFull = full
    }

    func reportMediaFailure() {
        mediaFailed = true
    }

    func reportMediaIdle() {
        mediaFailed = false
        mediaQuotaFull = false
    }

    func reportMediaSynced(_ date: Date) {
        mediaFailed = false
        mediaQuotaFull = false
        if let lastSynced {
            if date > lastSynced { self.lastSynced = date }
        } else {
            lastSynced = date
        }
    }

    private func checkAccount() {
        guard TaborStore.syncs else { return }
        Task {
            let container = CKContainer(identifier: Self.containerId)
            let status = (try? await container.accountStatus()) ?? .couldNotDetermine
            account = status
            if status == .available {
                let user = try? await container.userRecordID().recordName
                if MediaSync.shared.updateAccountUser(user) {
                    quotaFull = false
                    lastFailed = false
                    lastSynced = nil
                }
                MediaSync.shared.reconcile()
            }
        }
    }

    private func handle(_ event: NSPersistentCloudKitContainer.Event) {
        guard let end = event.endDate else {
            running.insert(event.identifier)
            return
        }
        running.remove(event.identifier)
        if event.succeeded {
            lastFailed = false
            lastSynced = end
            if event.type == .export { quotaFull = false }
            if event.type == .import { changed() }
        } else if let error = event.error {
            lastFailed = true
            if Self.isQuotaExceeded(error) { quotaFull = true }
        }
    }

    static func isQuotaExceeded(_ error: Error) -> Bool {
        if let ck = error as? CKError {
            if ck.code == .quotaExceeded { return true }
            if ck.partialErrorsByItemID?.values.contains(where: isQuotaExceeded) == true { return true }
        }
        let ns = error as NSError
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, isQuotaExceeded(underlying) {
            return true
        }
        if let multiple = ns.userInfo[NSMultipleUnderlyingErrorsKey] as? [Error], multiple.contains(where: isQuotaExceeded) {
            return true
        }
        return false
    }

    /// Something changed from iCloud. Waits for a burst of changes to settle, then drops
    /// duplicates, follows model splits, clears stale 404s, and reconciles media.
    private func changed() {
        tidy?.cancel()
        tidy = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            let context = ModelContext(TaborStore.container)
            TaborStore.removeDuplicates(in: context)
            TaborStore.followSplits(in: context, catalog: Fleet.catalog)
            MediaSync.shared.clearMissingCache()
            MediaSync.shared.reconcile()
        }
    }
}
