import Foundation

/// Syncs starred models and saved HUNT filters across the user's devices via iCloud key-value
/// storage (<10 KB), keeping `UserDefaults.standard` as the source `@AppStorage` reads.
@MainActor
final class CloudPrefs {
    static let shared = CloudPrefs()

    private static let starredKey = "starredModels"
    private static let huntsKey = "savedHunts"
    private static let mergedKey = "cloudPrefsMerged"
    private static let syncedKeys = [starredKey, huntsKey]

    private let defaults = UserDefaults.standard
    private let kvs = NSUbiquitousKeyValueStore.default
    private var started = false
    private var applyingRemote = false
    private var lastLocal: [String: String] = [:]

    private init() {}

    func start() {
        guard !started else { return }
        started = true

        for key in Self.syncedKeys {
            lastLocal[key] = defaults.string(forKey: key) ?? ""
        }

        let center = NotificationCenter.default
        center.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: kvs, queue: .main) { note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            MainActor.assumeIsolated {
                self.pull(reason: reason, changedKeys: keys)
            }
        }
        center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.pushIfChanged()
            }
        }

        kvs.synchronize()
        initialSync()
    }

    private func initialSync() {
        let hasRemote = Self.syncedKeys.contains { kvs.string(forKey: $0) != nil }
        if !defaults.bool(forKey: Self.mergedKey) {
            if hasRemote {
                mergeAll()
                defaults.set(true, forKey: Self.mergedKey)
            } else {
                for key in Self.syncedKeys {
                    if let local = defaults.string(forKey: key), !local.isEmpty {
                        kvs.set(local, forKey: key)
                    }
                }
                kvs.synchronize()
            }
        } else if hasRemote {
            applyRemote(keys: Self.syncedKeys)
        }
    }

    private func pull(reason: Int?, changedKeys: [String]?) {
        let isInitial = reason == NSUbiquitousKeyValueStoreInitialSyncChange
            || reason == NSUbiquitousKeyValueStoreAccountChange
            || !defaults.bool(forKey: Self.mergedKey)
        if isInitial {
            mergeAll()
            defaults.set(true, forKey: Self.mergedKey)
            return
        }
        guard reason == NSUbiquitousKeyValueStoreServerChange else { return }
        let keys = changedKeys ?? Self.syncedKeys
        applyRemote(keys: keys.filter { Self.syncedKeys.contains($0) })
    }

    private func mergeAll() {
        applyingRemote = true
        defer { applyingRemote = false }

        let localStarred = StarredModels(rawValue: defaults.string(forKey: Self.starredKey) ?? "")
        let remoteStarred = StarredModels(rawValue: kvs.string(forKey: Self.starredKey) ?? "")
        let mergedStarred = CloudPrefsMerge.mergeStarred(local: localStarred, remote: remoteStarred).rawValue
        if !mergedStarred.isEmpty || kvs.string(forKey: Self.starredKey) != nil {
            writeLocal(mergedStarred, forKey: Self.starredKey)
            kvs.set(mergedStarred, forKey: Self.starredKey)
        }

        let localHunts = SavedHunts(rawValue: defaults.string(forKey: Self.huntsKey) ?? "[]")
        let remoteHunts = SavedHunts(rawValue: kvs.string(forKey: Self.huntsKey) ?? "[]")
        let mergedHunts = CloudPrefsMerge.mergeSavedHunts(local: localHunts, remote: remoteHunts).rawValue
        if !SavedHunts(rawValue: mergedHunts).list.isEmpty || kvs.string(forKey: Self.huntsKey) != nil {
            writeLocal(mergedHunts, forKey: Self.huntsKey)
            kvs.set(mergedHunts, forKey: Self.huntsKey)
        }

        kvs.synchronize()
    }

    private func applyRemote(keys: [String]) {
        applyingRemote = true
        defer { applyingRemote = false }
        for key in keys {
            guard let value = kvs.string(forKey: key) else { continue }
            writeLocal(value, forKey: key)
        }
    }

    private func writeLocal(_ value: String, forKey key: String) {
        lastLocal[key] = value
        if defaults.string(forKey: key) != value {
            defaults.set(value, forKey: key)
        }
    }

    private func pushIfChanged() {
        guard !applyingRemote else { return }
        var pushed = false
        for key in Self.syncedKeys {
            let current = defaults.string(forKey: key) ?? ""
            guard current != lastLocal[key] else { continue }
            lastLocal[key] = current
            kvs.set(current, forKey: key)
            pushed = true
        }
        if pushed { kvs.synchronize() }
    }
}
