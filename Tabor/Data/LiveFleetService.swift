import CoreLocation
import Foundation

/// Live GPS for every ZTM bus and tram, from Warsaw's open-data API. Polls about every 10 s
/// while the HUNT map is up, just after each new batch, and every 30 s on the camera. Off
/// those two it keeps going for a minute, so trails are still drawn if you hop back to HUNT,
/// then stops: on mobile data a poll every 30 s kept the radio from ever going idle while you
/// leafed through the book.
/// Low Power Mode slows HUNT to 20 s and drops the minute. Never in the background.
/// It comes through TABOR's proxy (proxy/ in the repo), which holds the city key, unless
/// you've typed your own key into Settings. With neither, everything live is quietly off.
@Observable @MainActor
final class LiveFleetService {
    static let shared = LiveFleetService()

    /// A key typed into Settings goes straight to the city instead of through the proxy.
    static let keyOverrideKey = "umApiKey"
    /// HUNT's rate when the city's next batch can't be timed (`LiveFeed.untilNextBatch`).
    static let interval: Duration = .seconds(10)
    /// Off HUNT: a third of the rate. A poll is only ~36 KB compressed, but each one wakes
    /// the radio, and trails don't need more.
    static let idleInterval: Duration = .seconds(30)
    /// HUNT's rate in Low Power Mode.
    static let lowPowerInterval: Duration = .seconds(20)
    /// How long the feed keeps going after the camera or HUNT closes.
    static let grace: TimeInterval = 60
    /// The client the app registers while it's in the foreground, whatever the tab. On its
    /// own it only keeps the feed going for `grace` after a screen that uses it closes.
    static let appClient = "app"
    /// Screens that want the fast rate. The camera only uses the feed to nudge OCR and fill
    /// in the line, which 30 s old positions do fine; every poll keeps the radio awake.
    static let fastClients: Set<String> = ["hunt"]

    enum Status: Equatable {
        case noKey, idle, loading, live
        case error(String)
        /// The city answers, but its newest position is this many seconds old (#67).
        case late(TimeInterval)
    }

    private(set) var snapshot: LiveSnapshot?
    private(set) var status: Status
    /// Vehicles around you at the last refresh or location change, nearest first.
    private(set) var nearby: [NearbyVehicle] = []
    /// Where vehicles have been over the last few minutes, for their direction.
    private(set) var trails = LiveTrails()

    @ObservationIgnored private var clients: Set<String> = []
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// Until when the app client alone keeps polling, after a screen closed.
    @ObservationIgnored private var graceUntil: Date?
    /// Where the current snapshot came from.
    @ObservationIgnored private var usedSource: Source?

    private init() {
        status = Self.source == nil ? .noKey : .idle
    }

    /// Your own key, straight to the city, or TABOR's proxy.
    enum Source: Equatable {
        case own(String)
        case proxy(URL)
    }

    static var source: Source? { overrideKey.map(Source.own) ?? proxy.map(Source.proxy) }

    /// A key typed into Settings.
    static var overrideKey: String? {
        let override = UserDefaults.standard.string(forKey: keyOverrideKey)?.trimmingCharacters(in: .whitespaces)
        return override?.isEmpty == false ? override : nil
    }

    /// The proxy's host from Config/Tabor.xcconfig (just the host: `//` starts a comment there).
    static var proxy: URL? {
        let host = (Bundle.main.object(forInfoDictionaryKey: "TaborLiveProxy") as? String)?.trimmingCharacters(in: .whitespaces)
        // An unset build setting comes through empty (or as the literal "$(…)" in odd setups).
        guard let host, !host.isEmpty, !host.hasPrefix("$(") else { return nil }
        return URL(string: "https://\(host)/v1/vehicles")
    }

    /// The snapshot, if it's recent enough to act on.
    func fresh(maxAge: TimeInterval = 60) -> LiveSnapshot? {
        guard let snapshot, Date().timeIntervalSince(snapshot.fetched) <= maxAge else { return nil }
        return snapshot
    }

    // MARK: - Who's watching

    private var fast: Bool { !clients.isDisjoint(with: Self.fastClients) }

    private var pollInterval: Duration {
        guard fast else { return Self.idleInterval }
        if LowPower.shared.on { return Self.lowPowerInterval }
        return snapshot.flatMap { LiveFeed.untilNextBatch(after: $0) }.map { .seconds($0) } ?? Self.interval
    }

    /// A screen that uses the feed is open, or one closed less than `grace` ago.
    private var wanted: Bool {
        if clients.contains(where: { $0 != Self.appClient }) { return true }
        guard clients.contains(Self.appClient), !LowPower.shared.on, let graceUntil else { return false }
        return graceUntil > Date()
    }

    /// The app client only keeps the feed (and trails) going; it doesn't ask for location.
    func start(_ client: String, precise: Bool = false) {
        let wasFast = fast
        clients.insert(client)
        if client != Self.appClient {
            LocationService.shared.startUpdating("live-\(client)", precise: precise)
        }
        guard poller == nil else {
            if fast, !wasFast { return retime() }
            // A live screen opening mid-way through a slow wait gets a fresh snapshot now if
            // it's due; the poller picks up the screen's rate after its current sleep.
            if client != Self.appClient, fresh(maxAge: fast ? 10 : 30) == nil { Task { await refresh() } }
            return
        }
        if wanted { startPolling() }
    }

    func setHuntPrecision(_ precise: Bool) {
        guard clients.contains("hunt") else { return }
        LocationService.shared.startUpdating("live-hunt", precise: precise)
    }

    func stop(_ client: String) {
        clients.remove(client)
        if client != Self.appClient {
            LocationService.shared.stopUpdating("live-\(client)")
            if clients == [Self.appClient] { graceUntil = Date().addingTimeInterval(Self.grace) }
        }
        if !wanted { stopPolling() }
    }

    /// Low Power Mode came on or went off.
    func powerChanged() {
        if wanted, poller == nil { startPolling() }
        if !wanted { stopPolling() }
    }

    private func startPolling() {
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let interval = self?.pollInterval else { return }
                try? await Task.sleep(for: interval)
                // Nothing on screen needs it any more: stop until something does.
                guard let self, !Task.isCancelled else { return }
                guard self.wanted else {
                    self.poller = nil
                    return
                }
            }
        }
    }

    /// HUNT opened during the camera's slow wait, which could leave it 30 s without a refresh:
    /// go by HUNT's rate from here. A recent snapshot still counts, so hopping between tabs
    /// doesn't ask any more often.
    private func retime() {
        poller?.cancel()
        guard fresh(maxAge: 10) != nil else { return startPolling() }
        let wait = pollInterval
        poller = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            if self.wanted { self.startPolling() } else { self.poller = nil }
        }
    }

    private func stopPolling() {
        refreshing?.cancel()
        refreshing = nil
        poller?.cancel()
        poller = nil
    }

    /// The key may have changed in Settings; starts over only if it really did.
    func keyChanged() {
        guard Self.source != usedSource else { return }
        refreshing?.cancel()
        refreshing = nil
        snapshot = nil
        nearby = []
        status = Self.source == nil ? .noKey : .idle
        if !clients.isEmpty { Task { await refresh() } }
    }

    // MARK: - Fetching

    // A shutter or tab switch can ask for the same positions while a poll is in flight.
    func refresh() async {
        if let refreshing { return await refreshing.value }
        let task = Task {
            await fetchSnapshot()
            if !Task.isCancelled { refreshing = nil }
        }
        refreshing = task
        await task.value
    }

    private func fetchSnapshot() async {
        guard !Task.isCancelled else { return }
        guard let source = Self.source else {
            status = .noKey
            return
        }
        if snapshot == nil { status = .loading }
        usedSource = source
        async let buses = Self.fetch(.bus, from: source)
        async let trams = Self.fetch(.tram, from: source)
        let results: [(VehicleKind, Result<[LiveVehicle], Error>)] = [(.bus, await buses), (.tram, await trams)]
        guard !Task.isCancelled else { return }
        var vehicles: [LiveVehicle] = []
        var failure: Error?
        var lag: TimeInterval?
        for (kind, result) in results {
            switch result {
            case .success(let list): vehicles += list
            case .failure(LiveFeed.Failure.late(let age)):
                // Nothing fresh of this kind: trams at night, or the feed has stalled. Last
                // round's positions would only get older, so none are kept.
                lag = min(lag ?? age, age)
            case .failure(let error):
                // The API drops single calls under load; keep that kind from the last round,
                // for as long as its positions would still count as fresh.
                failure = error
                vehicles += snapshot?.vehicles.filter {
                    $0.kind == kind && Date().timeIntervalSince($0.time) <= LiveFeed.maxAge
                } ?? []
            }
        }
        if results.allSatisfy({ if case .failure = $0.1 { true } else { false } }) {
            // Keep showing the last good snapshot; HUNT's status says the feed isn't answering.
            if let failure { status = .error(Self.describe(failure)) } else if let lag { status = .late(lag) }
            return
        }
        snapshot = LiveSnapshot(vehicles: vehicles, fetched: Date())
        trails.record(vehicles)
        status = .live
        locationMoved()
    }

    /// Recomputes `nearby`; called on each refresh and whenever the map sees you move.
    func locationMoved() {
        // Standing still sends no new fixes, so the last one counts for longer, as on HUNT.
        guard let snapshot = fresh(), let here = LocationService.shared.recent(maxAge: 300) else {
            nearby = []
            return
        }
        nearby = snapshot.nearby(lat: here.coordinate.latitude, lon: here.coordinate.longitude, within: LiveHints.boostRadius)
    }

    /// Off the main actor: reading a reply's couple of thousand rows there cost a frame or two
    /// of whatever was on screen (a map being panned, the viewfinder) at every poll.
    private nonisolated static func fetch(_ kind: VehicleKind, from source: Source) async -> Result<[LiveVehicle], Error> {
        let type = kind == .bus ? 1 : 2
        var request: URLRequest
        switch source {
        case .proxy(let url):
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "type", value: "\(type)")]
            request = URLRequest(url: c.url!)
        case .own(let token):
            // Straight to the city's new service (keys from dane.um.warszawa.pl/key-api).
            request = URLRequest(url: URL(string: "https://dane.um.warszawa.pl/api/action/get_ztm_lokalizacja_pojazdow")!)
            request.httpMethod = "POST"
            request.setValue(token, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"type": \#(type)}"#.utf8)
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return .success(try LiveFeed.parse(data, kind: kind))
        } catch {
            return .failure(error)
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case LiveFeed.Failure.message(let m): m
        case LiveFeed.Failure.malformed: String(localized: "The city's feed sent something unreadable.")
        case let e as URLError where e.code == .notConnectedToInternet: String(localized: "You're offline.")
        default: String(localized: "The city's feed didn't answer.")
        }
    }
}

extension HuntTrips {
    /// HUNT alone asks for these. Neither a slow reply nor a failure delays the city feed.
    nonisolated static func fetch(from proxy: URL) async -> HuntTrips? {
        let url = proxy.deletingLastPathComponent().appendingPathComponent("trips")
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? HuntTrips(data: data)
    }
}
