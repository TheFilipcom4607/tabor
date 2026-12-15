import Foundation
import Testing
@testable import TaborCore

private struct TagRow: Equatable {
    let key: String
    let tag: UUID?
    let label: String
}

@Test func syncDedupeKeepsLowestTagRegardlessOfOrder() {
    let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let mid = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
    let high = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!

    let a = TagRow(key: "dup", tag: high, label: "a")
    let b = TagRow(key: "dup", tag: low, label: "b")
    let c = TagRow(key: "dup", tag: mid, label: "c")

    let extrasForward = SyncDedupe.extras([a, b, c], key: \.key, tag: \.tag)
    let extrasReverse = SyncDedupe.extras([c, b, a], key: \.key, tag: \.tag)

    #expect(Set(extrasForward.map(\.label)) == ["a", "c"])
    #expect(Set(extrasReverse.map(\.label)) == ["a", "c"])
}

@Test func syncDedupeLeavesNilTagsAndUniqueRowsAlone() {
    let tag = UUID()
    let rows = [
        TagRow(key: "same", tag: nil, label: "untagged1"),
        TagRow(key: "same", tag: nil, label: "untagged2"),
        TagRow(key: "same", tag: tag, label: "tagged"),
        TagRow(key: "unique", tag: UUID(), label: "solo"),
    ]
    let extras = SyncDedupe.extras(rows, key: \.key, tag: \.tag)
    #expect(extras.isEmpty)
}

@Test func cloudPrefsMergeUnionsStarredModels() {
    let merged = CloudPrefsMerge.mergeStarred(
        local: StarredModels(["bus-a", "bus-b"]),
        remote: StarredModels(["bus-b", "tram-c"])
    )
    #expect(merged.ids == ["bus-a", "bus-b", "tram-c"])
}

@Test func cloudPrefsMergeSavedHuntsPreservesRemoteOrderDedupesAndCapsAtLimit() {
    func hunt(_ n: Int) -> SavedHunt {
        var t = HuntTargets()
        t.line = "\(n)"
        return SavedHunt(name: "Line \(n)", targets: t)
    }

    let remote = SavedHunts((1...8).map(hunt))
    let local = SavedHunts([hunt(3), hunt(9), hunt(10), hunt(11), hunt(12)])

    let merged = CloudPrefsMerge.mergeSavedHunts(local: local, remote: remote)
    #expect(merged.list.count == SavedHunts.limit)
    #expect(merged.list.map(\.name) == (1...10).map { "Line \($0)" })
}

@Test func mediaSyncPlanSkipsUncompactedUntilReady() {
    let input = MediaSyncInput(
        stickers: ["s1.png", "s2.heic"],
        photos: ["p1.jpg", "p2.heic", "p3.jpg"],
        localFiles: ["s1.png", "s2.heic", "p1.jpg", "p2.heic", "p3.jpg"],
        uncompactablePhotos: ["p3.jpg"],
        syncPhotos: true
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.toUpload == [
        .init(name: "s2.heic", kind: .sticker),
        .init(name: "p2.heic", kind: .photo),
        .init(name: "p3.jpg", kind: .photo),
    ])
}

@Test func mediaSyncPlanRespectsSyncPhotosOffAndInFlightAndUploaded() {
    let input = MediaSyncInput(
        stickers: ["s1.heic", "s2.heic", "s3.heic"],
        photos: ["p1.heic", "p2.heic"],
        localFiles: ["s1.heic", "s2.heic", "s3.heic", "p1.heic", "p2.heic"],
        uploadedFiles: ["s1.heic", "p1.heic"],
        inFlightCompaction: ["s2.heic"],
        syncPhotos: false
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.toUpload == [.init(name: "s3.heic", kind: .sticker)])
}

@Test func mediaSyncPlanEagerlyDownloadsStickersAndFallbackPhotosOnly() {
    let input = MediaSyncInput(
        stickers: ["s-missing.heic", "s-local.heic", "s-404.heic"],
        photos: ["p-with-sticker.heic", "p-fallback.heic", "p-fallback-404.heic"],
        fallbackPhotos: ["p-fallback.heic", "p-fallback-404.heic"],
        localFiles: ["s-local.heic"],
        missingRemoteFiles: ["s-404.heic", "p-fallback-404.heic"],
        syncPhotos: true
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.toDownload == ["s-missing.heic", "p-fallback.heic"])
}

@Test func mediaSyncPlanProtectsReferencedAndUndoFilesFromDeletion() {
    let input = MediaSyncInput(
        stickers: ["s-keep.heic"],
        photos: ["p-keep.heic"],
        localFiles: ["s-keep.heic", "p-keep.heic", "undo.heic", "orphan.heic"],
        pendingDeletes: ["p-keep.heic", "gone.heic"],
        protectedLocalFiles: ["undo.heic"],
        syncPhotos: true
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.toDeleteRemote == ["gone.heic"])
    #expect(work.localOrphans == ["orphan.heic"])
}

@Test func mediaSyncPlanSkipsUncompactedHeicAndHandlesUncompactableStickers() {
    let input = MediaSyncInput(
        stickers: ["s-raw.PNG", "s-tiny.png"],
        photos: ["p-big.HEIC", "p-small.heic", "p-uncompactable.heic"],
        localFiles: ["s-raw.PNG", "s-tiny.png", "p-big.HEIC", "p-small.heic", "p-uncompactable.heic"],
        uncompactedFiles: ["p-big.HEIC", "p-uncompactable.heic"],
        uncompactablePhotos: ["p-uncompactable.heic"],
        uncompactableStickers: ["s-tiny.png"],
        syncPhotos: true
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.toUpload == [
        .init(name: "s-tiny.png", kind: .sticker),
        .init(name: "p-small.heic", kind: .photo),
        .init(name: "p-uncompactable.heic", kind: .photo),
    ])
}

@Test func mediaSyncPlanSuppressesOrphanSweepDuringCompactionOrImport() {
    let input = MediaSyncInput(
        stickers: ["s-keep.heic"],
        localFiles: ["s-keep.heic", "unreferenced-new.heic"],
        suppressOrphanSweep: true
    )
    let work = MediaSyncPlan.plan(input)
    #expect(work.localOrphans.isEmpty)
}
