import Foundation

/// Optional trip details, keyed like WantedPin. The city's GPS feed decides what's on the map.
struct HuntTrips: Sendable {
    struct Trip: Decodable, Sendable {
        let line: String
        let brigade: String
        let time: Date
        let bearing: Double?
        let destination: String?
        let delay: Int?
        let stops: [String]

        /// The feed gives milliseconds, negative when early.
        var delayMinutes: Int? { delay.map { Int((Double($0) / 60_000).rounded()) } }
    }

    private let trips: [String: Trip]

    init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        trips = try decoder.decode([String: Trip].self, from: data)
    }

    /// The two feeds refresh independently. Don't carry a trip over to another duty or
    /// show old stops while one feed is stalled.
    func trip(for vehicle: LiveVehicle, now: Date = Date()) -> Trip? {
        guard let trip = trips["\(vehicle.kind.rawValue)#\(vehicle.number)"],
              trip.line == vehicle.line, trip.brigade == vehicle.brigade,
              abs(trip.time.timeIntervalSince(vehicle.time)) <= 30,
              abs(now.timeIntervalSince(trip.time)) <= 60 else { return nil }
        return trip
    }
}
