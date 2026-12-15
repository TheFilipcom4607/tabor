import Foundation

public enum MediaKind: String, Sendable, Equatable {
    case sticker
    case photo
}

/// Everything the media sync planner needs to decide what to upload, eagerly download, delete
/// remotely, or sweep as a local orphan. Pure value type so it can be unit-tested on macOS.
public struct MediaSyncInput: Sendable {
    public var stickers: Set<String>
    public var photos: Set<String>
    /// Photos for catches that have no sticker (downloaded eagerly so the book isn't blank).
    public var fallbackPhotos: Set<String>
    public var localFiles: Set<String>
    public var uploadedFiles: Set<String>
    public var missingRemoteFiles: Set<String>
    public var pendingDeletes: Set<String>
    public var inFlightCompaction: Set<String>
    /// Files still needing compaction (non-HEIC, or oversized HEIC) so they never upload raw.
    public var uncompactedFiles: Set<String>
    public var uncompactablePhotos: Set<String>
    public var uncompactableStickers: Set<String>
    public var protectedLocalFiles: Set<String>
    /// True while compaction or a backup import is writing files not yet saved in the book.
    public var suppressOrphanSweep: Bool
    public var syncPhotos: Bool

    public init(
        stickers: Set<String> = [],
        photos: Set<String> = [],
        fallbackPhotos: Set<String> = [],
        localFiles: Set<String> = [],
        uploadedFiles: Set<String> = [],
        missingRemoteFiles: Set<String> = [],
        pendingDeletes: Set<String> = [],
        inFlightCompaction: Set<String> = [],
        uncompactedFiles: Set<String> = [],
        uncompactablePhotos: Set<String> = [],
        uncompactableStickers: Set<String> = [],
        protectedLocalFiles: Set<String> = [],
        suppressOrphanSweep: Bool = false,
        syncPhotos: Bool = true
    ) {
        self.stickers = stickers
        self.photos = photos
        self.fallbackPhotos = fallbackPhotos
        self.localFiles = localFiles
        self.uploadedFiles = uploadedFiles
        self.missingRemoteFiles = missingRemoteFiles
        self.pendingDeletes = pendingDeletes
        self.inFlightCompaction = inFlightCompaction
        self.uncompactedFiles = uncompactedFiles
        self.uncompactablePhotos = uncompactablePhotos
        self.uncompactableStickers = uncompactableStickers
        self.protectedLocalFiles = protectedLocalFiles
        self.suppressOrphanSweep = suppressOrphanSweep
        self.syncPhotos = syncPhotos
    }
}

public struct MediaSyncWork: Equatable, Sendable {
    public struct UploadItem: Equatable, Sendable {
        public let name: String
        public let kind: MediaKind

        public init(name: String, kind: MediaKind) {
            self.name = name
            self.kind = kind
        }
    }

    public var toUpload: [UploadItem]
    public var toDownload: [String]
    public var toDeleteRemote: [String]
    public var localOrphans: [String]

    public init(toUpload: [UploadItem] = [], toDownload: [String] = [],
                toDeleteRemote: [String] = [], localOrphans: [String] = []) {
        self.toUpload = toUpload
        self.toDownload = toDownload
        self.toDeleteRemote = toDeleteRemote
        self.localOrphans = localOrphans
    }
}

/// Decides which media files to upload, eagerly download, delete from iCloud, or clean locally.
public enum MediaSyncPlan {
    public static func plan(_ input: MediaSyncInput) -> MediaSyncWork {
        let readyLocal = input.localFiles
            .subtracting(input.uploadedFiles)
            .subtracting(input.inFlightCompaction)

        // Never upload uncompacted PNG stickers unless compactSticker confirmed PNG is already smaller.
        let stickerUploads = readyLocal.intersection(input.stickers)
            .filter { !$0.lowercased().hasSuffix(".png") || input.uncompactableStickers.contains($0) }
            .sorted()
            .map { MediaSyncWork.UploadItem(name: $0, kind: .sticker) }

        // Never upload uncompacted photos (JPG, or oversized HEIC) unless PhotoStore.compact confirmed minimal.
        let photoUploads: [MediaSyncWork.UploadItem]
        if input.syncPhotos {
            photoUploads = readyLocal.intersection(input.photos)
                .subtracting(input.stickers)
                .filter {
                    ($0.lowercased().hasSuffix(".heic") && !input.uncompactedFiles.contains($0))
                        || input.uncompactablePhotos.contains($0)
                }
                .sorted()
                .map { MediaSyncWork.UploadItem(name: $0, kind: .photo) }
        } else {
            photoUploads = []
        }

        // Eagerly download stickers and fallback photos (catches without a sticker). Regular
        // photos download on demand when the user opens a vehicle page or exports a backup.
        let missingLocal = input.stickers.union(input.fallbackPhotos)
            .subtracting(input.localFiles)
            .subtracting(input.missingRemoteFiles)
        let stickerDownloads = missingLocal.intersection(input.stickers).sorted()
        let fallbackDownloads = missingLocal.subtracting(input.stickers).sorted()

        let referenced = input.stickers.union(input.photos)
        let toDeleteRemote = input.pendingDeletes.subtracting(referenced).sorted()
        let localOrphans = input.suppressOrphanSweep ? [] : input.localFiles
            .subtracting(referenced)
            .subtracting(input.protectedLocalFiles)
            .sorted()

        return MediaSyncWork(
            toUpload: stickerUploads + photoUploads,
            toDownload: stickerDownloads + fallbackDownloads,
            toDeleteRemote: toDeleteRemote,
            localOrphans: localOrphans
        )
    }
}
