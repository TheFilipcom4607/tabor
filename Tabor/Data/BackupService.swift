import Foundation
import SwiftData

/// Writes the whole book (sightings, hand-picked models, photos and stickers) to one ZIP,
/// and merges such a ZIP back in.
enum BackupService {
    /// Builds `TABOR backup <date>.zip` in the temporary folder, for the share sheet.
    static func export(_ manifest: BackupManifest) throws -> URL {
        let stamp = DateFormatter()
        // Fixed, as for the CSV: a phone on a 12-hour clock or another calendar wrote its own.
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TABOR backup \(stamp.string(from: manifest.exported)).zip")
        try? FileManager.default.removeItem(at: url)
        do {
            let zip = try ZipWriter(url: url)
            try zip.add(path: BackupManifest.fileName, data: manifest.encoded(), modified: manifest.exported)
            for file in manifest.files {
                // One file at a time, so memory stays flat however big the book is.
                try autoreleasepool {
                    guard let data = try? Data(contentsOf: PhotoStore.url(file)) else { return }
                    try zip.add(path: BackupManifest.photosFolder + file, data: data)
                }
            }
            try zip.finish()
        } catch {
            // Half a backup would only take up the room that ran out.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// Reads a backup and restores the photos it carries; the caller inserts the records. A
    /// picture that can't be read is left out and counted: one used to stop the whole restore.
    /// `written` are the pictures it put on disk, for the caller to take back if the records
    /// can't be saved; when it fails itself, it leaves none.
    static func read(_ url: URL) throws -> (manifest: BackupManifest, damaged: Int, written: [String]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let zip = try ZipReader(url: url)
        guard let path = zip.path(endingWith: BackupManifest.fileName) else { throw BackupError.missingManifest }
        let manifest = try BackupManifest.decode(zip.read(path))
        // Photos sit next to the manifest (inside a folder if the ZIP was re-made by Finder).
        let root = String(path.dropLast(BackupManifest.fileName.count))
        var damaged = 0
        var written: [String] = []
        do {
            for file in manifest.files where isPlainName(file) && !PhotoStore.exists(file) {
                try autoreleasepool {
                    let entry = root + BackupManifest.photosFolder + file
                    guard zip.contains(entry) else { return }
                    guard let data = try? zip.read(entry) else { damaged += 1; return }
                    try PhotoStore.write(data, name: file)
                    written.append(file)
                }
            }
        } catch {
            written.forEach(PhotoStore.delete)
            throw error
        }
        return (manifest, damaged, written)
    }

    static func manifest(sightings: [Sighting], manual: [ManualAssignment]) -> BackupManifest {
        BackupManifest(sightings: sightings.map { s in
            BackupManifest.Sighting(id: s.id, number: s.number, modelId: s.modelId, date: s.date,
                                    latitude: s.latitude, longitude: s.longitude, street: s.street,
                                    district: s.district, line: s.line, photoFile: s.photoFile,
                                    stickerFile: s.stickerFile, weatherCode: s.weatherCode,
                                    temperature: s.temperature, pairedWith: s.pairedWith, cover: s.cover,
                                    wrap: s.wrap)
        }, manual: manual.map { .init(number: $0.number, modelId: $0.modelId) })
    }

    /// Only bare file names land in the photo folder: no "../" tricks from a crafted ZIP.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && name != "." && name != ".."
    }
}

extension ModelContext {
    /// Adds what a backup holds that this book doesn't. Returns how many sightings were new.
    @discardableResult
    func restore(_ backup: BackupManifest, into sightings: [Sighting], manual: [ManualAssignment]) throws -> Int {
        let merged = backup.merge(existingIds: Set(sightings.map(\.id)), existingManual: Set(manual.map(\.number)))
        for r in merged.sightings {
            // A backup from before a model was split files the catch under the old id.
            let modelId = Fleet.catalog.moved(modelId: r.modelId, number: r.number) ?? r.modelId
            let s = Sighting(id: r.id, number: r.number, modelId: modelId, date: r.date, line: r.line,
                             photoFile: r.photoFile.flatMap(existingFile), stickerFile: r.stickerFile.flatMap(existingFile))
            s.latitude = r.latitude
            s.longitude = r.longitude
            s.street = r.street
            s.district = r.district
            s.weatherCode = r.weatherCode
            s.temperature = r.temperature
            s.pairedWith = r.pairedWith
            s.cover = r.cover
            s.wrap = r.wrap
            insert(s)
        }
        for a in merged.manual {
            insert(ManualAssignment(number: a.number, modelId: Fleet.catalog.moved(modelId: a.modelId, number: a.number) ?? a.modelId))
        }
        try saveOrRollBack()
        return merged.sightings.count
    }

    private func existingFile(_ name: String) -> String? {
        BackupService.isPlainName(name) && PhotoStore.exists(name) ? name : nil
    }
}
