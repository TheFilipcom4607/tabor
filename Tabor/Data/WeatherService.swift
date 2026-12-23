import Foundation
import SwiftData

/// Fills in the weather for geotagged catches, for the weather badges. Runs in the
/// background after launch and after new catches; old catches get filled in too.
@MainActor
enum WeatherService {
    static let enabledKey = "weatherLookup"
    /// The middle of Warsaw, for a catch with a district but no pin (approximate location).
    private static let centre = (52.23, 21.01)

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func backfill(_ sightings: [Sighting], context: ModelContext) async {
        guard isEnabled else { return }
        // Newest first, a bounded batch per run. A fresh catch qualifies once its geotag lands.
        let due = sightings
            .filter { $0.weatherCode == nil && position(of: $0) != nil }
            .sorted { $0.date > $1.date }
            .prefix(40)
        // One reply covers the whole day at this rounded position, often a whole burst.
        var groups: [URL: [Sighting]] = [:]
        var urls: [URL] = []
        for s in due {
            guard let (lat, lon) = position(of: s) else { continue }
            let url = OpenMeteo.url(latitude: lat, longitude: lon, date: s.date)
            if groups[url] == nil { urls.append(url) }
            groups[url, default: []].append(s)
        }
        var changed = false
        for url in urls {
            // A newer run (the book changed) takes over; keep what this one found.
            if Task.isCancelled { break }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            for s in groups[url] ?? [] {
                guard !s.isDeleted, s.modelContext != nil,
                      let reading = OpenMeteo.reading(from: data, at: s.date) else { continue }
                s.weatherCode = reading.code
                s.temperature = reading.temperature
                changed = true
            }
        }
        if changed { try? context.save() }
    }

    private static func position(of s: Sighting) -> (Double, Double)? {
        if let lat = s.latitude, let lon = s.longitude { return (lat, lon) }
        return s.district == nil ? nil : centre
    }
}
