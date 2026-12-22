import Combine
import CoreLocation
import MapKit
import SwiftData
import SwiftUI

/// The raw values are what's saved, so they stay as they were when the chips were renamed.
enum HuntFilter: String, CaseIterable {
    case uncaught = "ALL UNCAUGHT"
    case newModels = "NEW MODELS"
    /// Vehicles already in your book too, for when you just want to see what's running.
    case everything = "EVERYTHING"
    /// Every vehicle of a model you've starred, caught or not, across the city (#88). Only
    /// offered once something is starred; the chip is just a ★.
    case starred = "STARRED"

    var name: String {
        switch self {
        // Keys of their own: the chips need shorter words than the book and stats (in Polish
        // "NIEZŁAPANE · NOWE MODELE · WSZYSTKIE" doesn't fit next to FILTR). "Missing" (NIE MASZ),
        // not "new": testers took NEW MODELS for models new to the city (#54).
        case .uncaught: String(localized: "hunt.filter.uncaught", defaultValue: "UNCAUGHT")
        case .newModels: String(localized: "hunt.filter.missing", defaultValue: "MISSING")
        case .everything: String(localized: "hunt.filter.all", defaultValue: "ALL")
        case .starred: String(localized: "hunt.filter.starred", defaultValue: "STARRED")
        }
    }
}

/// What HUNT draws from the live feed, copied over only while it's the tab on screen.
@Observable @MainActor
private final class HuntFeed {
    private(set) var snapshot: LiveSnapshot?
    private(set) var status: LiveFleetService.Status
    private(set) var trails: LiveTrails

    init() {
        let service = LiveFleetService.shared
        snapshot = service.snapshot
        status = service.status
        trails = service.trails
    }

    /// True only when a newer live feed snapshot has arrived (status alone doesn't move pins).
    func hasSnapshotUpdate(from service: LiveFleetService) -> Bool {
        snapshot?.fetched != service.snapshot?.fetched
    }

    func takeStatus(_ service: LiveFleetService) {
        if status != service.status { status = service.status }
    }

    func take(_ service: LiveFleetService) {
        takeStatus(service)
        guard hasSnapshotUpdate(from: service) else { return }
        snapshot = service.snapshot
        trails = service.trails
    }

    func fresh(maxAge: TimeInterval = 60) -> LiveSnapshot? {
        guard let snapshot, Date().timeIntervalSince(snapshot.fetched) <= maxAge else { return nil }
        return snapshot
    }
}

/// Watches the service for HUNT. Only in the view tree while HUNT is on screen, so behind
/// another tab nothing of HUNT's hangs on the feed.
private struct FeedTap: View {
    let into: HuntFeed
    /// Publish the new trails together with the pins once the background work finishes.
    let refreshed: () -> Void
    private let service = LiveFleetService.shared

    // Nothing on appearing: HUNT takes the feed itself as it comes on screen.
    var body: some View {
        Color.clear
            .onChange(of: service.snapshot?.fetched) { refreshed() }
            .onChange(of: service.status) { into.takeStatus(service) }
    }
}

/// The dot by LIVE: blinks as new positions reach the map. Its own view, so a refresh doesn't
/// redraw the bar around it.
private struct StatusDot: View {
    let feed: HuntFeed
    let color: Color

    var body: some View {
        LiveDot(color: UIColor(color), glows: feed.status == .live, beat: feed.snapshot?.fetched)
            .frame(width: 6, height: 6)
    }
}

/// Where you are, as HUNT last took it: the same idea as `HuntFeed`. Read from the service
/// in HUNT's body, every fix worked the pins out again and sent the map through all of them
/// behind whatever tab was up: the camera keeps a fix going, and a catch asks for a sharp one.
@Observable @MainActor
private final class HuntFix {
    private(set) var latest: CLLocation?
    private(set) var isDenied = false
    private(set) var hasHeading = false

    init() { take(LocationService.shared) }

    /// True only when the GPS coordinate moved materially (restarting `CLLocationManager` on
    /// returning to HUNT redelivers the same stationary fix as a fresh `CLLocation` instance).
    func hasLocationUpdate(from location: LocationService) -> Bool {
        Self.moved(from: latest, to: location.latest)
    }

    static func moved(from old: CLLocation?, to new: CLLocation?) -> Bool {
        switch (old, new) {
        case (nil, nil): false
        case (nil, _), (_, nil): true
        case let (a?, b?): a.distance(from: b) >= 15
        }
    }

    func takeFlags(_ location: LocationService) {
        if isDenied != location.isDenied { isDenied = location.isDenied }
    }

    @discardableResult
    func take(_ location: LocationService) -> Bool {
        let moved = Self.moved(from: latest, to: location.latest)
        let stale = latest.map { Date().timeIntervalSince($0.timestamp) > 60 } ?? true
        if moved || stale {
            latest = location.latest
        }
        if isDenied != location.isDenied { isDenied = location.isDenied }
        if hasHeading != location.hasHeading { hasHeading = location.hasHeading }
        return moved
    }

    /// `LocationService.recent`, of the fix kept here.
    func recent(maxAge: TimeInterval = 60) -> CLLocation? {
        guard let latest, latest.timestamp.timeIntervalSinceNow > -maxAge, latest.horizontalAccuracy < 250 else { return nil }
        return latest
    }
}

/// Watches your position for HUNT. Only in the view tree while HUNT is on screen.
private struct FixTap: View {
    let into: HuntFix
    /// You've moved. Called in the pass that hands the fix over.
    let moved: () -> Void
    private let location = LocationService.shared

    // Nothing on appearing: HUNT takes the fix itself as it comes on screen.
    var body: some View {
        Color.clear
            .onChange(of: location.latest) {
                if into.take(location) { moved() }
            }
            .onChange(of: location.isDenied) { into.take(location) }
            .onChange(of: location.hasHeading) { into.take(location) }
    }
}

/// Watches `BookState.shared.huntKey` while HUNT is on screen. No `@Query` of its own, so
/// returning to HUNT never re-fetches SwiftData or recounts the book when nothing was caught.
private struct BookTap: View {
    let changed: () -> Void
    private let book = BookState.shared

    var body: some View {
        Color.clear
            .onChange(of: book.huntKey) { changed() }
    }
}

/// Equatable coordinate wrapper for `nowCoordinates` so `HuntMapView` can skip MapKit diffs when
/// nothing moved.
private struct MapCoord: Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    init(_ c: (latitude: Double, longitude: Double)) {
        latitude = c.latitude
        longitude = c.longitude
    }

    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// HUNT: every bus and tram running near you that isn't in your book yet, live (or, in the
/// ALL view, everything running).
/// Two rules on the map: a vehicle on its own is a tag with its line, vehicles that would
/// overlap become one bubble with their count; filled means a model you're missing, outlined
/// a model you already have. Colour is always rarity.
/// A filter (rarities, models) narrows it to what you're after, anywhere in the city.
struct HuntView: View, Equatable {
    /// Nothing is handed in from outside, so one HUNT is as good as another: without this,
    /// every pass of `RootView` (each tab switch, twice at a stick-in) counted as a change,
    /// ran this body behind the tab on screen and sent the map through all its pins again.
    nonisolated static func == (a: HuntView, b: HuntView) -> Bool { true }

    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall
    @Environment(\.lowPower) private var lowPower
    /// HUNT is the tab on screen. From the environment rather than the router's tab: reading
    /// that here redrew the whole map on every switch between any two tabs.
    @Environment(\.tabActive) private var onScreen
    @AppStorage("huntFilter") private var filter: HuntFilter = .uncaught
    /// Rarities and models picked in the filter sheet; empty shows everything.
    @AppStorage("huntTargets") private var targets = HuntTargets()
    @AppStorage("starredModels") private var starred = StarredModels()
    @State private var showFilters = false
    /// The search field in the header is open (#31): a fleet number or a line.
    @State private var searching = false
    @State private var query = ""
    @FocusState private var queryFocused: Bool
    /// A vehicle picked from the search: on the map and selected whatever the filters say.
    @State private var focusId: String?
    /// A vehicle to open once the feed has it: a Live Activity tap can land before the first poll.
    @State private var pendingFocus: String?
    /// Satellite photos (with street names) instead of the plain dark map.
    @AppStorage("huntSatellite") private var satellite = false

    /// The nearby list folded down to its title, for the whole map. Stays how you left it.
    @AppStorage("huntListFolded") private var listFolded = false
    /// Settings: a tapped vehicle's whole line until it's clear which way it's going.
    @AppStorage(Self.wholeRouteKey) private var showsWholeRoute = true
    static let wholeRouteKey = "huntWholeRoute"
    /// The wrap banner's vehicles, listed under it when there's more than one.
    @State private var wrapsListed = false
    /// The wrap banner closed with its ✕, until the app starts again.
    @State private var wrapsHidden = false

    private let service = LiveFleetService.shared
    /// The feed as HUNT last took it. Not the service itself: read here, every poll redrew
    /// the map behind whatever tab was up. `FeedTap` keeps it current while HUNT is on screen.
    @State private var live = HuntFeed()
    private let location = LocationService.shared
    /// Your position as HUNT last took it. `FixTap` keeps it current while HUNT is on screen.
    @State private var fix = HuntFix()
    private let routes = RoutesUpdater.shared
    private let track = TrackService.shared
    private let catalog = Fleet.catalog

    @State private var position: MapCameraPosition = .region(Self.warsaw)
    /// Opened on the default 3 km view around you, once there was a fix to open it on.
    @State private var centered = false
    @State private var pins: [WantedPin] = []
    /// Vehicles merge only within smaller squares (`fineLimit`). Decided with the pins: right
    /// after a pan the map has only part of them, and counting those flipped it back and forth.
    @State private var fine = false
    /// The book, counted when it changes. Kept rather than counted where it's needed: counting
    /// goes through every catch, and every refresh and pan did it.
    @State private var caught = CollectionStats(sightings: [])
    /// False until the book's first count is in: pins made before it would all read as uncaught.
    @State private var bookRead = false
    /// `BookState.shared.huntKey` that `caught` was built from.
    @State private var bookKey: Int?
    /// Last routes feed tag `matches` was built from.
    @State private var lastRouteFeed: String?
    /// True once `recompute` has completed at least once (so an empty result doesn't re-trigger
    /// on every return to HUNT).
    @State private var computedOnce = false
    /// Off-main pin computation in flight; cancelled on a newer trigger or leaving HUNT.
    @State private var recomputeTask: Task<Void, Never>?
    /// Vehicles out in an event wrap you haven't caught them in, anywhere, nearest first.
    @State private var wrapsOut: [WantedPin] = []
    /// Each vehicle placed on its route, when it could be, as of the last refresh.
    @State private var matches: [String: RouteMatch] = [:]
    /// Where pins sit on the map: slid along their route to where they probably are now, since
    /// every fix is some seconds old. Distances and sorting stay on the fix itself.
    @State private var nowCoordinates: [String: MapCoord] = [:]
    /// Moves on while a vehicle is selected, so its pin creeps along between polls.
    @State private var tick = Date()
    /// The stop list being scrolled (#74). Not observed: flipping it mustn't redraw the map.
    @State private var stopScroll = StopScroll()
    @State private var selectedId: String?
    /// The map keeps the selected vehicle in view as it drives, until you move the map yourself.
    @State private var following = false
    /// A small bubble you tapped: its vehicles, listed so you can pick one.
    @State private var openGroup: [String]?
    /// The selected vehicle's whole run, stop by stop, on the card and the map.
    @State private var routeOpen = false
    /// The selected vehicle's line, both ways, while its trail is too short to say which.
    @State private var wholeRoute: WholeRoute?
    /// The map has had a moment to draw itself. Pins wait for it on the first open, or they
    /// land on an empty grid before there are any streets under them.
    @State private var mapReady = false
    /// Where the card starts and the map ends, in points from the top: what's left of the map
    /// between the header and the card is where things are shown.
    @State private var cardTop: CGFloat?
    @State private var mapBottom: CGFloat?
    /// On a wide screen: the side panel's right edge and the map's, for the open part beside it.
    @State private var panelEdge: CGFloat?
    @State private var mapRight: CGFloat?
    /// What the map is showing: pins cover it, however far you zoom out.
    @State private var mapRegion: MKCoordinateRegion?
    /// The map's rotation, for your dot and the pins' arrows. Not state of this view: it changes
    /// every frame of a turn, and redrawing the whole map that often made the compass lag (#52).
    @State private var turn = MapTurn()
    /// The map turned the way you're facing, centred on you (the second tap on 3 KM).
    /// Anything else that moves the map ends it.
    @State private var facing = false
    private var mapCenter: CLLocationCoordinate2D? { mapRegion?.center }

    private static let warsaw = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 52.2297, longitude: 21.0122),
        span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06))
    /// Kilometres from the centre past which the feed has nothing (the suburban lines end
    /// about 40 km out): further than this, you're not in Warsaw.
    private static let feedReach = 50.0

    var body: some View {
        // Read once: the stored filter is decoded from a string on every read.
        let picked = targets
        let shown = shown(pins, picked: picked)
        let selected = shown.first { $0.id == selectedId }

        ZStack(alignment: .top) {
            map(onMap(shown))
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { mapBottom = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { mapRight = $0 }

            LinearGradient(stops: [
                .init(color: Palette.bg.opacity(0.94), location: 0),
                .init(color: Palette.bg.opacity(0.78), location: 0.48),
                .init(color: Palette.bg.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(height: picked.isEmpty ? 168 : 212)
                .ignoresSafeArea(edges: [.top, .horizontal])
                .allowsHitTesting(false)

            Group {
                if wide {
                    widePanel(shown: shown, selected: selected, picked: picked)
                } else if tall {
                    tallPanel(shown: shown, selected: selected, picked: picked)
                } else {
                    phonePanel(shown: shown, selected: selected, picked: picked)
                }
            }
            .animation(.snappy, value: offDefaultView)
            .animation(.snappy, value: facing)
            .animation(.snappy, value: following)
            .animation(.snappy, value: picked)
            .animation(.snappy, value: wrapsOut.first?.id)
            // Here rather than `withAnimation` at the tap, which a stored setting only half
            // follows: the card shut at once and its title slid down the map after it.
            .animation(.snappy(duration: 0.28), value: listFolded)
        }
        .background(Palette.bg.ignoresSafeArea())
        .background {
            if onScreen {
                FeedTap(into: live) {
                    // Gliding every pin redraws the whole map, which stutters a stop list being
                    // scrolled (#74): it waits for the list to settle.
                    if stopScroll.active { stopScroll.missed = true } else { recompute(animated: true) }
                }
                FixTap(into: fix) {
                    centerOnceOnYou()
                    service.locationMoved()
                    recompute(animated: false)
                }
                BookTap {
                    recompute(animated: false)
                }
            }
        }
        .foregroundStyle(Palette.ink)
        .sheet(isPresented: $showFilters) {
            HuntFilterSheet(targets: $targets, running: cityWide(), withCaught: withCaught, hasFix: hasFix)
        }
        // The tab stays alive behind the others once opened, so it comes back at once: the
        // fast polling and the refreshes only run while it's the one on screen.
        .onChange(of: onScreen, initial: true) { _, on in
            turn.active = on
            guard on else {
                recomputeTask?.cancel()
                recomputeTask = nil
                service.stop("hunt")
                return
            }
            let t = CACurrentMediaTime()
            let mapChanged = turn.pending.map(settleCamera) ?? false
            turn.pending = nil
            service.start("hunt", precise: needsPreciseFix)
            routes.prepare()
            // Models a fleet update dropped can't match anything; don't leave them as ghost chips.
            let known = targets.models.filter { catalog.model(id: $0) != nil }
            if known != targets.models { targets.models = known }
            if starred.isEmpty, filter == .starred { filter = .uncaught }
            if !centered {
                fix.take(location)
                centerOnceOnYou()
            }
            live.takeStatus(service)
            fix.takeFlags(location)
            let bookChanged = !bookRead || (BookState.shared.ready && bookKey != BookState.shared.huntKey)
            let feedChanged = live.hasSnapshotUpdate(from: service)
            let fixChanged = fix.hasLocationUpdate(from: location)
            let routeChanged = lastRouteFeed != routes.book?.feed
            if pendingFocus != nil || mapChanged || !computedOnce || bookChanged || feedChanged || fixChanged || routeChanged {
                // Defer past the tab-switch commit so HUNT appears on frame 0 (with its existing
                // pins on return, or the centred map on first open), then computes off-main.
                recompute(animated: false, deferFrame: true)
            }
            TabTiming.step("huntOnScreen", since: t)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, onScreen { service.start("hunt", precise: needsPreciseFix) }
            if phase == .background { service.stop("hunt") }
        }
        .onChange(of: needsPreciseFix) { _, precise in
            service.setHuntPrecision(precise)
        }
        .onChange(of: wantsCompass, initial: true) { _, wanted in
            if wanted { location.startHeading("hunt") } else { location.stopHeading("hunt") }
        }
        // MapKit follows you on its own while facing; whatever ends facing leaves the map
        // where it is rather than letting it keep turning.
        .onChange(of: facing) { _, on in
            guard !on, position.followsUserLocation, let camera = turn.camera else { return }
            position = .camera(camera)
        }
        // A missing cache still releases the first pins, even offline.
        .onChange(of: routes.checkedDisk) {
            if routes.book == nil { recompute(animated: false) }
        }
        .onChange(of: routes.book?.feed) { recompute(animated: false) }
        .task(id: onScreen ? selectedId : nil) {
            if onScreen { await creep() }
        }
        .task(id: onScreen) {
            if onScreen { await waitForMap() }
        }
        .onChange(of: showsWholeRoute) { updateWholeRoute() }
        .onChange(of: picked) {
            selectedId = nil
            openGroup = nil
            recompute(animated: false)
        }
        // A searched vehicle stays on the map only while it's the one selected.
        .onChange(of: selectedId) {
            if selectedId != focusId, pendingFocus == nil { focusId = nil }
            routeOpen = false
            updateWholeRoute()
        }
        // Caught vehicles are only fetched for the ALL and ★ views.
        .onChange(of: filter) { filterChanged() }
        .onChange(of: starred) { starsChanged() }
        // SHOW ON MAP in the book: go to where that model is running, not the 3 km around you.
        .onChange(of: router.huntModel, initial: true) { _, id in
            guard let id else { return }
            router.huntModel = nil
            centered = true
            selectedId = nil
            // The service's newest feed: HUNT's own copy is only refreshed after the tab is up,
            // and may be from when HUNT was last on screen.
            fit(cityWide(service.snapshot).filter { $0.model.id == id && targets.matches($0) })
        }
        // A tracked vehicle's Live Activity: straight to it on the map (#61).
        .onChange(of: router.huntVehicle, initial: true) { _, id in
            guard let id else { return }
            router.huntVehicle = nil
            focus(on: id)
        }
    }

    /// Header and filters at the top, the card at the bottom, the map between them.
    private func phonePanel(shown: [WantedPin], selected: WantedPin?, picked: HuntTargets) -> some View {
        VStack(spacing: 12) {
            topChrome(picked: picked)
            Spacer()
            mapButtons(selected: selected)
            bottomCard(shown: shown, selected: selected)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { cardTop = $0 }
        }
    }

    /// An opened foldable: header, filters and the card in a panel down the left, a phone's
    /// width, and the map buttons in the far corner, so the map gets the rest of the screen.
    private func widePanel(shown: [WantedPin], selected: WantedPin?, picked: HuntTargets) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 12) {
                topChrome(picked: picked)
                bottomCard(shown: shown, selected: selected)
                    .padding(.horizontal, 14)
                Spacer(minLength: 10)
            }
            .frame(width: Self.panelWidth)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { panelEdge = $0 }
            // Behind the panel the map fades out, as it does behind the header on a phone.
            .background {
                LinearGradient(colors: [Palette.bg.opacity(0.8), Palette.bg.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .padding(.trailing, -60)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 8) {
                Spacer()
                if let tracked = track.trackedId, tracked != selectedId {
                    trackedButton(tracked)
                        .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
                }
                HStack(spacing: 6) {
                    if let selected, !following {
                        followButton(selected)
                            .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
                    }
                    if here != nil, offDefaultView || facing || fix.hasHeading {
                        locationButton
                            .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
                    }
                    mapStyleButton
                }
            }
            .glassContainer(spacing: 6)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    private static let panelWidth: CGFloat = 390

    /// Upright or half folded: the map above the fold, the card or the list below it on a
    /// solid half of its own, like a laptop's keyboard.
    private func tallPanel(shown: [WantedPin], selected: WantedPin?, picked: HuntTargets) -> some View {
        FoldSplit {
            VStack(spacing: 12) {
                topChrome(picked: picked)
                Spacer()
                mapButtons(selected: selected)
                    .padding(.bottom, 10)
            }
        } bottom: {
            bottomCard(shown: shown, selected: selected)
                .frame(maxWidth: 560)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Palette.bg.ignoresSafeArea(edges: [.bottom, .horizontal]))
        }
    }

    @ViewBuilder
    private func topChrome(picked: HuntTargets) -> some View {
        header
        filterBar
        if !picked.isEmpty {
            targetChips
                .padding(.top, -4)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
        if !wrapsHidden, let out = wrapsOut.first, !wrapsOut.contains(where: { $0.id == selectedId }) {
            wrapBanner(out)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func mapButtons(selected: WantedPin?) -> some View {
        HStack(spacing: 6) {
            if let tracked = track.trackedId, tracked != selectedId {
                trackedButton(tracked)
                    .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            if let selected, !following {
                followButton(selected)
                    .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
            }
            if here != nil, offDefaultView || facing || fix.hasHeading {
                locationButton
                    .transition(.scale(scale: 0.8, anchor: .trailing).combined(with: .opacity))
            }
            mapStyleButton
        }
        .glassContainer(spacing: 6)
        .padding(.horizontal, 14)
    }

    /// Rows a list shows before it scrolls: a phone keeps the map above it open, the side
    /// panel has the screen's height to itself.
    private func rows(_ phone: CGFloat) -> CGFloat { wide ? phone + 3 : tall ? phone + 2 : phone }

    /// The open part of the map isn't a band above a card at the bottom: work regions out
    /// from `openPart`.
    private var framed: Bool { wide || tall }

    /// The pins the header toggle and the filter let through.
    private func shown(_ pins: [WantedPin], picked: HuntTargets) -> [WantedPin] {
        pins.filter { pin in
            let wanted = switch filter {
            case .uncaught: pin.kind != .caught
            case .newModels: pin.kind == .newModel
            case .everything: true
            case .starred: starred.contains(pin.model.id)
            }
            // A line from the search shows all of it, like the search counted (#37).
            // Out in a wrap you haven't caught it in: wanted in every view.
            return ((wanted || pin.wrap != nil || picked.line != nil) && picked.matches(pin)) || pin.id == focusId
        }
    }

    /// Keep a sharp fix for the nearby list, directions and tracking. Only relax it
    /// when even the nearest edge of the map is beyond the list's 3 km radius.
    private var needsPreciseFix: Bool {
        guard onScreen, !facing, selectedId == nil, track.trackedId == nil,
              let region = mapRegion, let you = fix.latest?.coordinate else { return true }
        func nearest(_ value: Double, _ center: Double, _ span: Double) -> Double {
            min(max(value, center - span / 2), center + span / 2)
        }
        let edge = (nearest(you.latitude, region.center.latitude, region.span.latitudeDelta),
                    nearest(you.longitude, region.center.longitude, region.span.longitudeDelta))
        return Geo.km((you.latitude, you.longitude), edge) * 1000 <= Wanted.radius
    }

    /// The compass is only for your dot's cone and the facing map, so it rests while HUNT is
    /// hidden or the map is panned to where your dot isn't.
    private var wantsCompass: Bool {
        guard onScreen else { return false }
        guard !facing, let r = mapRegion, let you = fix.latest?.coordinate else { return true }
        // A little past the edge, so the cone is already turning as the dot slides back in.
        return abs(you.latitude - r.center.latitude) < r.span.latitudeDelta * 0.6
            && abs(you.longitude - r.center.longitude) < r.span.longitudeDelta * 0.6
    }

    /// Keep a margin for panning. The list still needs all nearby vehicles even at street zoom.
    private func onMap(_ shown: [WantedPin]) -> [WantedPin] {
        // mapRegion settles at the end of the animation. Include the destination
        // during the flight back to 3 KM, before the next feed calculation.
        let target = position.region
        guard let current = mapRegion ?? target else { return shown }
        func near(_ pin: WantedPin, _ r: MKCoordinateRegion) -> Bool {
            abs(pin.vehicle.latitude - r.center.latitude) < r.span.latitudeDelta
                && abs(pin.vehicle.longitude - r.center.longitude) < r.span.longitudeDelta
        }
        return shown.filter { p in
            p.id == selectedId || near(p, current) || target.map { near(p, $0) } == true
        }
    }

    // MARK: - Map

    private func map(_ shown: [WantedPin]) -> some View {
        // Picked on the map itself: follow it, above the card that opens.
        let selection = Binding<String?>(get: { selectedId }, set: { id in
            selectedId = id
            if let pin = shown.first(where: { $0.id == id }) { follow(pin) }
        })
        let selectedPin = shown.first { $0.id == selectedId }
        let now = selectedPin.flatMap(creeping)
        let pinGroups = turn.same(mapReady ? groups(shown) : [])
        return HuntMapView(
            position: $position,
            selection: selection,
            selectedId: selectedId,
            groups: pinGroups,
            selectedPin: selectedPin,
            selectedNow: now,
            selectedTick: selectedId == nil ? nil : tick,
            liveFetched: live.snapshot?.fetched,
            trails: live.trails,
            nowCoordinates: nowCoordinates,
            starred: starred,
            routeOpen: routeOpen,
            wholeRoute: now == nil ? wholeRoute : nil,
            namedStops: (mapRegion?.span.longitudeDelta ?? 1) < Self.stopNameSpan,
            yourStop: now.flatMap(yourStop),
            satellite: satellite,
            turn: turn,
            onSelectedIdChanged: { id in
                if id != nil { facing = false }
                guard let id else {
                    following = false
                    return
                }
                Haptics.shared.tick()
                guard id.hasPrefix("group:"), let g = pinGroups.first(where: { $0.id == id }) else {
                    // Picked from the open list: keep it, so closing the card goes back to it.
                    if openGroup?.contains(id) != true { openGroup = nil }
                    return
                }
                selectedId = nil
                // A few vehicles, or already zoomed in (a pętla, a stop): list them to pick from.
                // A big crowd further out: zoom in until it comes apart.
                if g.pins.count <= 6 || (mapRegion?.span.longitudeDelta ?? 1) < 0.02 {
                    withAnimation(.snappy) { openGroup = g.pins.map(\.id) }
                } else {
                    zoom(into: g)
                }
            }
        )
        .equatable()
        .onReceive(turn.ended) { ctx in
            // MapKit can finish a move after the tab switch.
            guard turn.active else {
                turn.pending = ctx
                return
            }
            if settleCamera(ctx) { recompute(animated: false) }
        }
    }

    private func settleCamera(_ ctx: MapCameraUpdateContext) -> Bool {
        turn.update(ctx.camera)
        if position.positionedByUser {
            following = false
            facing = false
        }
        // Turning in place doesn't change the pins (#52).
        guard turn.moved(ctx.camera) else { return false }
        mapRegion = ctx.region
        return true
    }

    /// Vehicles merged only where their tags would really sit on top of each other. The
    /// selected one stands alone.
    private func groups(_ shown: [WantedPin]) -> [PinGroup] {
        let rest = shown.filter { $0.id != selectedId }
        let lone = shown.filter { $0.id == selectedId }.map { PinGroup(lead: $0, pins: [$0]) }
        guard let region = mapRegion ?? position.region else { return lone + rest.map { PinGroup(lead: $0, pins: [$0]) } }
        let width = max(region.span.longitudeDelta, position.region?.span.longitudeDelta ?? 0)
        return Wanted.group(rest, across: width, fineLimit: fine ? Self.fineMost : 0).groups + lone
    }

    /// Where the map centres to keep a vehicle in view at the current zoom. The card opens over
    /// the bottom of the map, its top edge a little below the middle, so the vehicle sits in
    /// the open part above it. North-up, so latitude runs up the screen.
    private func region(showing coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion? {
        guard let span = mapRegion?.span else { return nil }
        let open = openPart
        // With the route open the card covers more: the middle of what's left. Beside a side
        // panel it's always the middle of the open part.
        let middle = routeOpen || framed ? open.middle : 0.35
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: coordinate.latitude - span.latitudeDelta * (0.5 - middle),
                                                                 longitude: coordinate.longitude - span.longitudeDelta * (open.centre - 0.5)),
                                  span: span)
    }

    /// The part of the map between the header and the map buttons over the card, as fractions
    /// of its height from the top.
    private var openPart: (top: Double, bottom: Double, middle: Double, left: Double, right: Double, centre: Double) {
        if wide {
            // Beside the panel, above the tab bar and the map buttons in the corner.
            // Until both are measured, about where the panel ends on an opened Duo.
            let left = panelEdge.flatMap { edge in mapRight.map { min(edge / max($0, 1), 0.6) } } ?? 0.42
            let top = 0.06, bottom = 0.82, right = 0.97
            return (top, bottom, (top + bottom) / 2, left, right, (left + right) / 2)
        }
        let top = targets.isEmpty ? 0.19 : 0.24
        if tall, let mapBottom, mapBottom > 0 {
            // Above the fold, less the row of map buttons standing on it.
            let bottom = min(max((WideLayout.foldY - 56) / mapBottom, top + 0.1), 0.9)
            return (top, bottom, (top + bottom) / 2, 0, 1, 0.5)
        }
        guard let cardTop, let mapBottom, mapBottom > 0 else { return (top, 0.5, (top + 0.5) / 2, 0, 1, 0.5) }
        // The row of map buttons (FOLLOW, 3 KM, the globe) stands on the card.
        let bottom = min(max((cardTop - 56) / mapBottom, top + 0.1), 0.9)
        return (top, bottom, (top + bottom) / 2, 0, 1, 0.5)
    }

    /// A region with `points` in the open part of the map, no closer than `minSpan` degrees of
    /// latitude. North-up; the span keeps the map's own shape, so MapKit takes it as it is.
    private func region(fitting points: [(latitude: Double, longitude: Double)], minSpan: Double) -> MKCoordinateRegion? {
        guard let current = mapRegion, !points.isEmpty else { return nil }
        let lats = points.map(\.latitude), lons = points.map(\.longitude)
        let midLat = (lats.min()! + lats.max()!) / 2, midLon = (lons.min()! + lons.max()!) / 2
        let k = cos(midLat * .pi / 180)
        // Width over height, in metres.
        let shape = current.span.longitudeDelta * k / current.span.latitudeDelta
        let open = openPart
        // Room to spare: a pin's tag stands above its point.
        let tall = (lats.max()! - lats.min()!) * 1.35 / (open.bottom - open.top)
        let across = (lons.max()! - lons.min()!) * k * 1.2 / shape / (open.right - open.left)
        let lat = max(tall, across, minSpan), lon = lat * shape / k
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: midLat - (0.5 - open.middle) * lat,
                                                                 longitude: midLon - (open.centre - 0.5) * lon),
                                  span: MKCoordinateSpan(latitudeDelta: lat, longitudeDelta: lon))
    }

    /// Opens or closes the selected vehicle's whole run. Open, the map pulls back to show all of
    /// it above the taller card; closed, it goes back to following the vehicle.
    private func toggleRoute(_ pin: WantedPin) {
        Haptics.shared.tick()
        withAnimation(.snappy) { routeOpen.toggle() }
        guard routeOpen else { return follow(pin) }
        following = false
        // Once the card has grown, so the open part is measured with it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard routeOpen, let now = creeping(pin),
                  let region = region(fitting: [now.coordinate] + now.shape.path(from: now.along, to: now.shape.length),
                                      minSpan: Self.stopSpan) else { return }
            withAnimation(.easeInOut(duration: 0.7)) { position = .region(region) }
        }
    }

    /// Pulls back to show the whole line, while that's what's drawn.
    private func show(_ route: WholeRoute) {
        Haptics.shared.tick()
        following = false
        guard let region = region(fitting: route.paths.joined().map { ($0.latitude, $0.longitude) }, minSpan: Self.stopSpan) else { return }
        withAnimation(.easeInOut(duration: 0.7)) { position = .region(region) }
    }

    /// A stop picked on the card: close enough on the map to read its name.
    private func show(stop: RouteStop) {
        Haptics.shared.tick()
        following = false
        guard let region = region(fitting: [(stop.latitude, stop.longitude)], minSpan: Self.stopSpan) else { return }
        withAnimation(.easeInOut(duration: 0.6)) { position = .region(region) }
    }

    /// Where you'd wait for it, when its route comes past you.
    private func yourStop(_ match: RouteMatch) -> RouteStop? {
        guard let here else { return nil }
        return match.yourStop(lat: here.latitude, lon: here.longitude)?.stop
    }

    /// A phone that can spare the work of telling more vehicles apart. Every iPhone with 8 GB
    /// has an A17 Pro or newer (it reports a bit under 8); the map stutters on older ones (#85).
    private static let roomy = ProcessInfo.processInfo.physicalMemory > 7_000_000_000

    /// The most tags and bubbles the map may hold before vehicles merge the usual way. MapKit's
    /// work at each refresh and pan goes by their number, and the centre has about 270 with the
    /// usual merging, on every phone: this stays under that.
    private static let fineMost = 220

    /// The same, when working out the pins. Changing over swaps every tag on the map, so it
    /// takes clearly fewer to come apart again at the zoom they were merged at.
    private func fineLimit(across width: Double) -> Int {
        guard Self.roomy, !lowPower else { return 0 }
        return fine ? Self.fineMost : turn.cell == Wanted.cell(across: width) ? 170 : 190
    }

    /// Tags on screen above which a refresh moves them without the glide.
    private static let glideLimit = 40

    /// Stop names show on the map below this span (degrees of longitude, about 1 km across).
    private static let stopNameSpan = 0.015
    /// A stop shown on its own: a few streets, close enough for the names (degrees of latitude).
    private static let stopSpan = 0.008

    /// Glide to a vehicle, keeping the zoom, and keep it in view from now on.
    private func follow(_ pin: WantedPin) {
        following = true
        guard let region = region(showing: pin.coordinate) else { return }
        withAnimation(.easeInOut(duration: 0.5)) { position = .region(region) }
    }

    private func zoom(into g: PinGroup) {
        let lats = g.pins.map(\.vehicle.latitude), lons = g.pins.map(\.vehicle.longitude)
        let current = mapRegion?.span ?? Self.warsaw.span
        // Fit the group with room to spare, and always at least a few times closer.
        let span = MKCoordinateSpan(
            latitudeDelta: min(current.latitudeDelta / 3, max((lats.max()! - lats.min()!) * 2.5, 0.002)),
            longitudeDelta: min(current.longitudeDelta / 3, max((lons.max()! - lons.min()!) * 2.5, 0.002)))
        // Off to the side of a side panel, in the middle of the map you can see.
        let open = openPart
        let center = CLLocationCoordinate2D(latitude: (lats.max()! + lats.min()!) / 2 - (framed ? span.latitudeDelta * (0.5 - open.middle) : 0),
                                            longitude: (lons.max()! + lons.min()!) / 2 - span.longitudeDelta * (open.centre - 0.5))
        withAnimation(.easeInOut(duration: 0.6)) { position = .region(MKCoordinateRegion(center: center, span: span)) }
    }

    /// "❄ CHRISTMAS 2025 IS OUT · LINE 7 · 2.3 KM": a wrap only runs for a few weeks, so
    /// HUNT says so whatever the filters. Tapping flies to it, or with several out lists them
    /// to pick from.
    private func wrapBanner(_ nearest: WantedPin) -> some View {
        let more = wrapsOut.count - 1
        let listed = wrapsListed && more > 0
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    guard more > 0 else { return pickWrap(nearest) }
                    Haptics.shared.tick()
                    withAnimation(.snappy) { wrapsListed.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: nearest.wrap?.symbol ?? "sparkles").font(.system(size: 12, weight: .bold))
                        Mono(String(localized: "\(nearest.wrap?.nameDisplay ?? "") IS OUT", comment: "HUNT banner: a vehicle in an event wrap is running"),
                             size: 11, weight: 700, spacing: 0.05, color: Palette.foilDeep)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        // What gives way on a narrow phone: the name of the wrap stays whole.
                        if !listed {
                            Mono([more > 0 ? nil : String(localized: "LINE \(nearest.vehicle.line)"),
                                  hasFix ? HuntDistance.text(nearest.distance) : nil,
                                  more > 0 ? "+\(more)" : nil].compactMap { $0 }.joined(separator: " · "),
                                 size: 10.5, weight: 600, spacing: 0.03, color: Palette.foilDeep.opacity(0.75))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        Image(systemName: more > 0 ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .rotationEffect(.degrees(listed ? 180 : 0))
                    }
                    .padding(.vertical, 9)
                    .padding(.leading, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(more > 0 ? Text("\(nearest.wrap?.nameDisplay ?? "") IS OUT")
                                    : Text("\(nearest.model.name) \(String(nearest.vehicle.number)) is out in its \(nearest.wrap?.nameDisplay.lowercased() ?? "") wrap. Show it"))
                .accessibilityValue(more > 0 ? Text("\(wrapsOut.count) OUT NOW") : Text(verbatim: ""))
                Button {
                    Haptics.shared.tick()
                    withAnimation(.snappy) { wrapsHidden = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .opacity(0.75)
                        .padding(.leading, 10)
                        .padding(.trailing, 14)
                        .frame(maxHeight: .infinity)
                        .hitArea(top: 6, bottom: 6, sides: 0, trailing: 14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .fixedSize(horizontal: false, vertical: true)
            if listed {
                VStack(spacing: 0) {
                    ForEach(wrapsOut) { pin in wrapRow(pin, under: nearest) }
                }
                .padding(.bottom, 5)
                .transition(.opacity)
            }
        }
        .foregroundStyle(Palette.foilDeep)
        .background {
            let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
            // Still: turning, it was most of what HUNT drew with nobody touching it.
            shape.fill(Palette.foilInk)
                .shadow(color: Palette.foilInk.opacity(0.35), radius: 10, y: 4)
                .overlay { Foil().clipShape(shape) }
        }
        .padding(.horizontal, 20)
    }

    /// One of the vehicles under the banner: its model, number and line, and its wrap when it
    /// isn't the one the banner names.
    private func wrapRow(_ pin: WantedPin, under nearest: WantedPin) -> some View {
        Button { pickWrap(pin) } label: {
            HStack(spacing: 10) {
                Image(systemName: pin.vehicle.kind == .tram ? "tram.fill" : "bus.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pin.model.name(of: pin.vehicle.number))
                        .font(TaborFont.grotesk(14.5, 600))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Mono([pin.subtitle(showDistance: false, showKind: false),
                          pin.wrap?.name == nearest.wrap?.name ? nil : pin.wrap?.nameDisplay].compactMap { $0 }.joined(separator: " · "),
                         size: 10.5, weight: 600, color: Palette.foilDeep.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 4)
                if hasFix {
                    Mono(HuntDistance.text(pin.distance), size: 11, weight: 700, spacing: 0.04, color: Palette.foilDeep)
                        .fixedSize()
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 13)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    private func pickWrap(_ pin: WantedPin) {
        Haptics.shared.wrapAdded()
        withAnimation(.snappy) { wrapsListed = false }
        focus(on: pin.id)
    }

    // MARK: - Chrome

    @ViewBuilder
    private var header: some View {
        if searching {
            searchField
        } else {
            titleRow
        }
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            Mono("HUNT", size: 12, spacing: 0.16, color: .white.opacity(0.85))
            Spacer()
            Button {
                Haptics.shared.tick()
                withAnimation(.snappy) {
                    searching = true
                    selectedId = nil
                    openGroup = nil
                }
                queryFocused = true
            } label: {
                Label(String(localized: "SEARCH").sentenceCased, systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .controlGlass(interactive: true)
                    .hitArea(top: 4, bottom: 4, sides: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search for a fleet number or a line")
            HStack(spacing: 6) {
                StatusDot(feed: live, color: statusColor)
                Mono(statusText, size: 10.5, weight: 600, spacing: 0.1, color: .white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .controlGlass()
        }
        .glassContainer(spacing: 8)
        .padding(.top, 6)
        .padding(.horizontal, 20)
    }

    /// Replaces the title row while searching: the field, and Cancel to close it.
    private var searchField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                TextField("", text: $query, prompt: Text("Fleet number or line").foregroundStyle(.white.opacity(0.45)))
                    .font(TaborFont.mono(14, 600))
                    .foregroundStyle(Palette.ink)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($queryFocused)
                    .onSubmit(pickTopResult)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.5))
                            .hitArea(top: 6, bottom: 6, sides: 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .controlGlass(Capsule(), interactive: true)
            Button { endSearch() } label: {
                Text("Cancel")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .controlGlass(Capsule(), interactive: true)
                    .hitArea(top: 4, bottom: 4, sides: 4)
            }
            .buttonStyle(.plain)
        }
        .glassContainer(spacing: 8)
        .padding(.top, 6)
        .padding(.horizontal, 20)
        .transition(.opacity)
    }

    private var filterBar: some View {
        // With the ★ view the row is one chip longer than a 390 pt phone has room for in
        // Polish (NIEZŁAPANE got cut): chips sit a little tighter, and FILTER is just its icon
        // until a filter is on.
        let tight = !starred.isEmpty
        return HStack(spacing: tight ? 5 : 7) {
            HStack(spacing: 0) {
                ForEach(HuntFilter.allCases.filter { $0 != .starred || !starred.isEmpty }, id: \.self) { f in
                    let on = f == filter
                    Button {
                        guard !on else { return }
                        Haptics.shared.tick()
                        withAnimation(.snappy) {
                            filter = f
                            selectedId = nil
                            openGroup = nil
                        }
                    } label: {
                        // A chip never wraps: a long translation shrinks a touch instead. The ★
                        // view is just the star: the row is full on a 390 pt phone in Polish.
                        Group {
                            if f == .starred {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(on ? Palette.bg : Palette.yellow)
                                    .padding(.horizontal, -2)
                                    .frame(minHeight: 16)
                            } else {
                                Text(f.name.sentenceCased)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(on ? Palette.bg : Palette.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                        }
                        .padding(.vertical, 7)
                        .padding(.horizontal, tight ? 9 : 12)
                        .background(on ? Palette.ink : .clear, in: Capsule())
                        // Taller to tap than they look, so a hurried thumb doesn't zoom the map
                        // instead (#109): half the gap to the header, all of it to the chips below.
                        .hitArea(top: 6, bottom: 8, sides: 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(f.name.sentenceCased)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .controlGlass()
            Spacer(minLength: 0)
            filterButton(compact: tight)
        }
        .glassContainer(spacing: tight ? 5 : 7)
        .padding(.horizontal, 20)
    }

    /// Opens the filter sheet; lit, with the number of picks, while a filter is on.
    private func filterButton(compact: Bool) -> some View {
        let on = !targets.isEmpty
        let iconOnly = compact && !on
        return Button {
            Haptics.shared.tick()
            showFilters = true
        } label: {
            Group {
                if iconOnly {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .controlGlass(Circle(), interactive: true)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 11.5, weight: .bold))
                        Text(on ? String(targets.count) : String(localized: "FILTER").sentenceCased)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, compact ? 11 : 12)
                    .frame(height: 36)
                    .controlGlass(Capsule(), tint: on ? Palette.radar : nil, interactive: true)
                }
            }
            .foregroundStyle(on ? Palette.bg : Palette.ink)
            // As the chips, and out towards the screen's edge too: people open their saved
            // filter in a hurry (#109).
            .hitArea(top: 6, bottom: 8, sides: 3, trailing: 14)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Filter, \(targets.count) picked" : "Filter")
    }

    /// What the filter is set to, one removable chip each.
    private var targetChips: some View {
        let picked = targets
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if let kind = picked.kind {
                    targetChip((kind == .bus ? String(localized: "BUSES ONLY") : String(localized: "TRAMS ONLY")).sentenceCased,
                               color: Palette.ink) { targets.kind = nil }
                }
                ForEach(Tier.allCases.filter { picked.tiers.contains($0) }, id: \.self) { t in
                    targetChip(t.name.sentenceCased, color: t.mapColor) { targets.tiers.subtract([t]) }
                }
                ForEach(picked.models.compactMap(catalog.model(id:)).sorted { $0.name < $1.name }) { m in
                    targetChip(m.name, color: m.tier.mapColor) { targets.models.subtract([m.id]) }
                }
                if let line = picked.line {
                    targetChip(String(localized: "Line \(line)"), color: Palette.ink) { targets.line = nil }
                }
                ForEach(picked.lengths.sorted(), id: \.self) { l in
                    targetChip(l.name.sentenceCased, color: Palette.ink) { targets.lengths.remove(l) }
                }
                ForEach(ModelSpecs.Drive.allCases.filter { picked.drives.contains($0) }, id: \.self) { d in
                    targetChip(d == .cng || d == .lng ? d.name : d.name.sentenceCased, color: Palette.ink) { targets.drives.remove(d) }
                }
                ForEach(ModelSpecs.Floor.allCases.filter { picked.floors.contains($0) }, id: \.self) { f in
                    targetChip(f.name, color: Palette.ink) { targets.floors.remove(f) }
                }
                ForEach(Livery.allCases.filter { picked.paints.contains($0) }, id: \.self) { l in
                    let label = l == .autosanPrototype ? String(localized: "Autosan prototype") : l.name.sentenceCased
                    targetChip(label, color: Palette.ink) { targets.paints.remove(l) }
                }
                ForEach(picked.generations.sorted(by: >), id: \.self) { g in
                    targetChip("Urbino \(g.roman)", color: Palette.ink) { targets.generations.remove(g) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 5)
        }
        .padding(.vertical, -5)
        .scrollIndicators(.hidden)
    }

    private func targetChip(_ text: String, color: Color, remove: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.tick()
            withAnimation(.snappy) { remove() }
        } label: {
            HStack(spacing: 6) {
                Text(text)
                    .font(TaborFont.grotesk(12.5, 600))
                    .foregroundStyle(color)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .heavy))
                    .foregroundStyle(color.opacity(0.7))
            }
            .padding(.vertical, 6)
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .controlGlass(Capsule(), tint: Palette.radar.opacity(0.18), interactive: true)
            .hitArea(top: 5, bottom: 5, sides: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(text) from the filter")
    }

    /// Like Apple Maps' arrow: away from the 3 km around you, it goes back there; on it, it
    /// turns the map the way you're facing; facing, it turns it back to north.
    private var locationButton: some View {
        let away = !facing && offDefaultView
        return Button {
            if facing || away { return resetView() }
            Haptics.shared.tick()
            following = false
            facing = true
            turnToFacing()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: facing ? "location.north.line.fill" : away ? "location" : "location.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(String(localized: "3 KM").sentenceCased)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(Palette.radar)
            .padding(.horizontal, 11)
            .frame(height: 36)
            .controlGlass(Capsule(), tint: facing ? Palette.radar.opacity(0.22) : nil, interactive: true)
            .preGlassShadow()
            .hitArea(top: 4, bottom: 4, sides: 2)
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel(facing ? "Turn the map back to north"
                            : away ? "Back to 3 kilometres around you" : "Turn the map the way you're facing")
    }

    /// Back to following the selected vehicle: shown once you've moved the map away from it.
    private func followButton(_ pin: WantedPin) -> some View {
        Button {
            Haptics.shared.tick()
            follow(pin)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "scope")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(String(localized: "FOLLOW").sentenceCased)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(Palette.radar)
            .padding(.horizontal, 11)
            .frame(height: 36)
            .controlGlass(Capsule(), interactive: true)
            .preGlassShadow()
            .hitArea(top: 4, bottom: 4, sides: 2)
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel("Follow #\(pin.vehicle.number) on the map")
    }

    /// Back to the vehicle on the Lock Screen, once you've wandered off it (#61).
    private func trackedButton(_ id: String) -> some View {
        let number = id.split(separator: "#").last.map(String.init) ?? id
        return Button {
            Haptics.shared.tick()
            focus(on: id)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(verbatim: "\(String(localized: "TRACKING").sentenceCased) #\(number)")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(Palette.radar)
            .padding(.horizontal, 11)
            .frame(height: 36)
            .controlGlass(Capsule(), interactive: true)
            .preGlassShadow()
            .hitArea(top: 4, bottom: 4, sides: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show tracked #\(number) on the map")
    }

    /// Flips between the plain map and satellite; shows the one you'd switch to.
    private var mapStyleButton: some View {
        Button {
            Haptics.shared.tick()
            satellite.toggle()
        } label: {
            Image(systemName: satellite ? "map.fill" : "globe.europe.africa.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .controlGlass(Circle(), interactive: true)
                .preGlassShadow()
                .hitArea(top: 4, bottom: 4, sides: 4)
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel(satellite ? "Show the map" : "Show satellite")
    }

    /// The default view: you in the middle, the 3 km the list covers around you.
    private func defaultRegion() -> MKCoordinateRegion? {
        guard let here = fix.recent(maxAge: 300)?.coordinate ?? mapCenter else { return nil }
        guard framed, let mapBottom, let mapRight, mapRight > 0 else {
            return MKCoordinateRegion(center: here, latitudinalMeters: Wanted.radius * 2, longitudinalMeters: Wanted.radius * 2)
        }
        // Beside a side panel or above the fold: the 6 km across the open part, you in its
        // middle, and the map's own shape so MapKit takes the region as it is.
        let open = openPart
        let across = Wanted.radius * 2 / (open.right - open.left)
        let span = MKCoordinateRegion(center: here, latitudinalMeters: across * mapBottom / mapRight, longitudinalMeters: across).span
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: here.latitude - span.latitudeDelta * (0.5 - open.middle),
                                                                 longitude: here.longitude - span.longitudeDelta * (open.centre - 0.5)),
                                  span: span)
    }

    /// Zoomed in or out from the default, or panned (or walked) away from its centre.
    private var offDefaultView: Bool {
        guard let region = mapRegion, let here else { return false }
        // Width, not height: on a tall phone screen the region fits the 6 km across. Beside a
        // side panel, the width and the middle of the open part.
        let open = openPart
        let across = Geo.km((region.center.latitude, region.center.longitude - region.span.longitudeDelta / 2),
                            (region.center.latitude, region.center.longitude + region.span.longitudeDelta / 2)) * 1000 * (open.right - open.left)
        let zoom = across / (Wanted.radius * 2)
        if zoom < 0.6 || zoom > 1.6 { return true }
        let middle = (region.center.latitude + (framed ? region.span.latitudeDelta * (0.5 - open.middle) : 0),
                      region.center.longitude + region.span.longitudeDelta * (open.centre - 0.5))
        return Geo.km((here.latitude, here.longitude), middle) > 0.5
    }

    private func centerOnceOnYou() {
        guard !centered, let region = defaultRegion(), fix.recent(maxAge: 300) != nil else { return }
        centered = true
        position = .region(region)
    }

    /// Facing: you in the middle, the map turned the way the phone points. MapKit's own
    /// following, which turns the map smoothly without redrawing HUNT; moving the camera
    /// ourselves on each compass reading juddered and lagged (#52). It starts a few streets
    /// across rather than at 3 km, but pinching keeps it following.
    private func turnToFacing() {
        withAnimation(.easeInOut(duration: 0.5)) { position = .userLocation(followsHeading: true, fallback: position) }
    }

    private func resetView() {
        guard let region = defaultRegion() else { return }
        Haptics.shared.tick()
        following = false
        facing = false
        withAnimation(.easeInOut(duration: 0.7)) { position = .region(region) }
    }

    @ViewBuilder
    private func bottomCard(shown: [WantedPin], selected: WantedPin?) -> some View {
        Group {
            if searching {
                searchCard(HuntSearch.results(for: query, snapshot: live.snapshot, catalog: catalog))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let selected {
                PinCard(pin: selected, owned: caught.progress(model: selected.model),
                        mine: caught.vehicle(number: selected.vehicle.number, modelId: selected.model.id),
                        showDistance: hasFix, motion: motion(of: selected),
                        nextStops: creeping(selected)?.upcoming(stops: 3).stops.map(\.name) ?? [],
                        ending: creeping(selected)?.ending(within: 3),
                        route: creeping(selected).map { PinCard.Route(match: $0, yours: yourStop($0)) },
                        routeOpen: routeOpen,
                        wholeRoute: wholeRoute?.title,
                        onRoute: { if let wholeRoute { show(wholeRoute) } else { toggleRoute(selected) } },
                        onStop: show(stop:),
                        onScrolling: stopsScrolling,
                        track: trackButton(selected),
                        trackedStop: track.isTracking(selected) ? track.trackedStop : nil,
                        onTrackStop: { trackTo(selected, stop: $0) },
                        onOpen: {
                            if selected.kind == .caught {
                                router.openVehicle(modelId: selected.model.id, number: selected.vehicle.number)
                            } else {
                                router.openModel(selected.model.id)
                            }
                        },
                        onCatch: { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { router.tab = .catchTab } },
                        onClose: { withAnimation(.snappy) { selectedId = nil } })
                .id(selected.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let ids = openGroup {
                let members = ids.compactMap { id in shown.first { $0.id == id } }
                groupList(members)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let empty = emptyState(shown: shown) {
                empty
            } else {
                wantedList(listed(shown))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: selectedId)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: openGroup)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: searching)
    }

    // MARK: - Search

    /// What the search found: lines running now, then the vehicles with that number.
    private func searchCard(_ results: HuntSearch.Results) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                SectionHeading(String(localized: "SEARCH").sentenceCased)
                Text("Type a fleet number to find that vehicle, or a line to see everything running on it.")
                    .font(TaborFont.grotesk(14))
                    .foregroundStyle(Palette.sub)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            } else if results.isEmpty {
                SectionHeading(String(localized: "NOTHING FOUND").sentenceCased)
                Text("No line “\(query)” is running right now, and no vehicle has that number.")
                    .font(TaborFont.grotesk(14))
                    .foregroundStyle(Palette.sub)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(results.lines, id: \.self) { l in lineRow(l) }
                        ForEach(results.vehicles, id: \.self) { v in searchedVehicleRow(v) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(maxHeight: rows(4.5) * Self.rowHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .huntCard()
    }

    private func lineRow(_ l: HuntSearch.Line) -> some View {
        Button { pickLine(l) } label: {
            HStack(spacing: 10) {
                Image(systemName: l.kind == .bus ? "bus.fill" : "tram.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.radar)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Line \(l.line)"))
                        .font(TaborFont.grotesk(14.5, 600))
                    Mono(String(localized: "\(l.count) OUT NOW"), size: 10.5, color: Palette.sub)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    private func searchedVehicleRow(_ v: HuntSearch.Vehicle) -> some View {
        let mine = caught.vehicle(number: v.number, modelId: v.model.id) != nil
        let accent = v.model.tier.mapColor
        return Button { pickVehicle(v) } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(mine ? .clear : accent)
                    .strokeBorder(accent, lineWidth: 1.5)
                    .frame(width: 5, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Mono("#\(v.number)" as String, size: 12, weight: 700, spacing: 0.04, color: Palette.ink)
                            .fixedSize()
                        Text(v.model.name(of: v.number))
                            .font(TaborFont.grotesk(14.5, 600))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Mono(searchedSubtitle(v, mine: mine), size: 10.5, color: v.live == nil ? Palette.faint : Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 4)
                Image(systemName: v.live == nil ? "book.closed" : "location.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(v.live == nil ? Palette.faint : Palette.radar)
            }
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    /// "LINE 523 · 2.1 KM · IN YOUR BOOK", or "NOT OUT NOW · OPEN IN BOOK".
    private func searchedSubtitle(_ v: HuntSearch.Vehicle, mine: Bool) -> String {
        guard let live = v.live else { return String(localized: "NOT OUT NOW · OPEN IN BOOK") }
        let user = here
        let distance = user.map { Geo.km(($0.latitude, $0.longitude), (live.latitude, live.longitude)) * 1000 }
        return [live.line.isEmpty ? nil : String(localized: "LINE \(live.line)"), distance.map(HuntDistance.text),
                mine ? String(localized: "IN YOUR BOOK") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Return on the keyboard: the answer, when there's only one; a list stays up to pick from.
    private func pickTopResult() {
        let r = HuntSearch.results(for: query, snapshot: live.snapshot, catalog: catalog)
        switch (r.lines.count, r.vehicles.count) {
        case (1, 0): pickLine(r.lines[0])
        case (0, 1): pickVehicle(r.vehicles[0])
        default: break
        }
    }

    /// Everything on that line, across the city, through the filter (so it shows as a chip).
    /// It replaces other picks: a line with LEGENDARY still on would usually show nothing.
    private func pickLine(_ l: HuntSearch.Line) {
        Haptics.shared.detent()
        endSearch()
        withAnimation(.snappy) { targets = HuntTargets(line: l.line) }
        // The map only draws pins around where you're looking: go to where the line is.
        fit(cityWide())
    }

    /// Frames these vehicles in the open part of the map above the card.
    private func fit(_ pins: [WantedPin]) {
        guard !pins.isEmpty else { return }
        // Beside a side panel the open part isn't a band across the map: work it out.
        if framed, let region = region(fitting: pins.map { ($0.vehicle.latitude, $0.vehicle.longitude) }, minSpan: 0.02) {
            following = false
            facing = false
            withAnimation(.easeInOut(duration: 0.7)) { position = .region(region) }
            return
        }
        let lats = pins.map(\.vehicle.latitude), lons = pins.map(\.vehicle.longitude)
        // The open part runs from under the header (a fifth of the way down) to the card's top
        // edge (about 60%): the pins get that band, a little inside it, and its middle is
        // nearly a tenth of the map above the map's own centre.
        let latSpan = max((lats.max()! - lats.min()!) * 2.8, 0.02)
        let span = MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: max((lons.max()! - lons.min()!) * 1.25, 0.01))
        let center = CLLocationCoordinate2D(latitude: (lats.max()! + lats.min()!) / 2 - latSpan * 0.09,
                                            longitude: (lons.max()! + lons.min()!) / 2)
        following = false
        facing = false
        withAnimation(.easeInOut(duration: 0.7)) { position = .region(MKCoordinateRegion(center: center, span: span)) }
    }

    /// Running: fly to it and open its card. Not out: its page in the book.
    private func pickVehicle(_ v: HuntSearch.Vehicle) {
        Haptics.shared.detent()
        endSearch()
        guard let live = v.live else {
            return router.openVehicle(modelId: v.model.id, number: v.number)
        }
        focus(on: "\(live.kind.rawValue)#\(live.number)")
    }

    /// Fly to a running vehicle and open its card, past the filters. If the feed hasn't come
    /// in yet, it opens as soon as it does.
    private func focus(on id: String) {
        // Opened cold from a Live Activity: don't let the first fix pull the map back to you.
        centered = true
        focusId = id
        pendingFocus = id
        recompute(animated: false)
    }

    private func endSearch() {
        queryFocused = false
        withAnimation(.snappy) { searching = false }
        query = ""
    }

    /// The vehicles in a tapped bubble; picking one opens its card (and ✕ on that card
    /// comes back here).
    private func groupList(_ members: [WantedPin]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: String(localized: "\(members.count) HERE"))
                Spacer()
                CloseButton { withAnimation(.snappy) { openGroup = nil } }
            }
            pinList(members, visibleRows: rows(4.5)) { pin in
                withAnimation(.snappy) { selectedId = pin.id }
                follow(pin)
            }
        }
        .padding(16)
        .huntCard()
    }

    private static let rowHeight: CGFloat = 50

    /// Rows that fit their content; past `visibleRows` the list scrolls, with the half row
    /// peeking out to say so.
    private func pinList(_ pins: [WantedPin], visibleRows: CGFloat, action: @escaping (WantedPin) -> Void) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(pins) { pin in pinRow(pin) { action(pin) } }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(height: min(CGFloat(pins.count), visibleRows) * Self.rowHeight)
    }

    private func pinRow(_ pin: WantedPin, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(pin.kind == .newModel ? pin.accent : .clear)
                    .strokeBorder(pin.accent, lineWidth: 1.5)
                    .frame(width: 5, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Mono(pin.model.tier.name, size: 9.5, weight: 700, spacing: 0.12, color: pin.accent)
                            .fixedSize()
                        Text(pin.model.name(of: pin.vehicle.number))
                            .font(TaborFont.grotesk(14.5, 600))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Mono(pin.subtitle(showDistance: false), size: 10.5, color: Palette.sub)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if hasFix {
                    VStack(alignment: .trailing, spacing: 3) {
                        Mono(HuntDistance.text(pin.distance), size: 11, weight: 700, spacing: 0.04, color: Palette.ink)
                        if let m = motion(of: pin) {
                            Mono(m.short, size: 8.5, weight: 700, spacing: 0.1, color: m.color)
                        }
                    }
                    .fixedSize()
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                }
            }
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    /// The ★ view is the whole city's worth of them: the map goes to where they all are, as
    /// SHOW ON MAP does for one model.
    private func filterChanged() {
        recompute(animated: false)
        guard filter == .starred else { return }
        // Picked just after launch: don't let the first fix pull the map back to you.
        centered = true
        selectedId = nil
        fit(cityWide().filter { starred.contains($0.model.id) && targets.matches($0) })
    }

    /// The last star taken off: the ★ view has nothing left to show, and its chip goes.
    private func starsChanged() {
        if starred.isEmpty, filter == .starred { filter = .uncaught }
        recompute(animated: false)
    }

    /// The ALL and ★ views fetch vehicles already in your book too.
    private var withCaught: Bool { filter == .everything || filter == .starred }

    /// Hunting across the whole city: a filter that picks something, or the ★ view.
    private var cityWideHunt: Bool { targets.isCityWide || filter == .starred }

    /// The list sticks to what's actually near you, even with all of Warsaw on the map.
    private func nearYou(_ shown: [WantedPin]) -> [WantedPin] {
        hasFix ? shown.filter { $0.distance <= Wanted.radius } : shown
    }

    /// Unfiltered: what's within 3 km, most wanted first. Filtered: every match in the city,
    /// nearest first (to you, or to the map's centre without a fix) — you're after something
    /// specific, so how far it is matters most.
    private func listed(_ shown: [WantedPin]) -> [WantedPin] {
        guard cityWideHunt else { return nearYou(shown) }
        return shown.sorted { $0.distance < $1.distance }
    }

    /// "UNCAUGHT NEARBY", or "MISSING TRAM MODELS NEARBY" with trams picked.
    private var nearbyTitle: String {
        switch (filter, targets.kind) {
        case (.newModels, nil): String(localized: "MISSING MODELS NEARBY")
        case (.newModels, .bus): String(localized: "MISSING BUS MODELS NEARBY")
        case (.newModels, .tram): String(localized: "MISSING TRAM MODELS NEARBY")
        case (.uncaught, nil): String(localized: "UNCAUGHT NEARBY")
        case (.uncaught, .bus): String(localized: "UNCAUGHT BUSES NEARBY")
        case (.uncaught, .tram): String(localized: "UNCAUGHT TRAMS NEARBY")
        case (.everything, nil): String(localized: "ALL NEARBY")
        case (.everything, .bus): String(localized: "BUSES NEARBY")
        case (.everything, .tram): String(localized: "TRAMS NEARBY")
        case (.starred, _): String(localized: "YOUR STARRED MODELS")
        }
    }

    private func wantedList(_ near: [WantedPin]) -> some View {
        // Above a fold the map doesn't gain anything from it.
        let folded = listFolded && !tall
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.shared.tick()
                listFolded.toggle()
            } label: {
                HStack(spacing: 8) {
                    // One line even with the count beside it on a 390 pt phone ("BRAKUJĄCE MODELE TRAMWAJÓW").
                    SectionLabel(text: !cityWideHunt ? nearbyTitle
                                 : filter == .starred && !targets.isCityWide ? String(localized: "YOUR STARRED MODELS")
                                 : String(localized: "MATCHING YOUR FILTER"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Mono(cityWideHunt ? "\(near.count) OUT NOW" : hasFix ? "\(near.count) WITHIN 3 KM" : "AROUND THE MAP CENTRE",
                         size: 9.5, color: Palette.sub)
                        .lineLimit(1)
                        .fixedSize()
                    if !tall {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.sub)
                            .rotationEffect(.degrees(folded ? 180 : 0))
                    }
                }
                .hitArea(top: 16, bottom: folded ? 16 : 4, sides: 16)
            }
            .buttonStyle(.plain)
            .disabled(tall)
            .accessibilityValue(folded ? Text("Folded") : Text(verbatim: ""))
            if !folded {
                Group {
                    if filter != .newModels {
                        HStack(spacing: 12) {
                            LegendSwatch(filled: true, text: String(localized: "MODEL YOU DON'T HAVE"))
                            LegendSwatch(filled: false, text: String(localized: "MODEL YOU HAVE"))
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                    Spacer().frame(height: 6)
                    pinList(near, visibleRows: rows(3.5)) { select($0) }
                }
                // Gone before the card has closed over them.
                .transition(.asymmetric(insertion: .opacity,
                                        removal: .opacity.animation(.easeOut(duration: 0.1))))
            }
        }
        .padding(16)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .huntCard()
        // The title rides on the card's edge instead of making its own way down.
        .geometryGroup()
    }

    /// Why there's nothing to hunt, when there isn't.
    private func emptyState(shown: [WantedPin]) -> MessageCard? {
        switch live.status {
        case .noKey:
            return MessageCard(icon: "key.fill", title: String(localized: "Live positions are off"),
                               text: String(localized: "HUNT needs a free dane.um.warszawa.pl key. Add yours in ME › Settings › Live data."))
        case .error(let why) where live.fresh(maxAge: 120) == nil:
            return MessageCard(icon: "antenna.radiowaves.left.and.right.slash", title: String(localized: "The city's feed is down"),
                               text: String(localized: "\(why) Trying again every 10 seconds."))
        // Every position the city sends is old: say so rather than that nothing runs near you (#67).
        case .late(let age) where live.fresh(maxAge: 120) == nil:
            return MessageCard(icon: "clock.badge.exclamationmark", title: String(localized: "The city's feed is running late"),
                               text: String(localized: "Its newest positions are \(Int((age / 60).rounded())) min old. Trying again every 10 seconds."))
        default: break
        }
        // The feed can be ready before the first pins, while cached routes decode.
        if !computedOnce || live.snapshot == nil {
            return MessageCard(icon: "dot.radiowaves.left.and.right", title: String(localized: "Finding what's running…"), text: nil)
        }
        if fix.isDenied, mapCenter == nil {
            return MessageCard(icon: "location.slash.fill", title: String(localized: "Location is off"),
                               text: String(localized: "Turn it on to see what's running around you — or pan the map to look anywhere."),
                               action: (String(localized: "Open Settings"), {
                                   if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                               }))
        }
        if cityWideHunt {
            guard shown.isEmpty else { return nil }
            if filter == .starred, !targets.isCityWide {
                return MessageCard(icon: "star", title: String(localized: "None of your starred models is out"),
                                   text: String(localized: "They show up here the moment one is. Star a model on its page in the book, or on its card here."))
            }
            return MessageCard(icon: "line.3.horizontal.decrease.circle", title: String(localized: "Nothing out that matches"),
                               text: targets.line == nil && filter == .newModels
                                   ? String(localized: "None of it is a model you're missing. Switch to Uncaught, or widen the filter.")
                                   : targets.line != nil || withCaught
                                   ? String(localized: "Nothing on your filter is running right now. It shows up here the moment one is.")
                                   : String(localized: "Nothing on your filter that you haven't caught is running right now. It shows up here the moment one is."),
                               action: (String(localized: "Clear the filter"), { withAnimation(.snappy) { targets = HuntTargets() } }))
        }
        if nearYou(shown).isEmpty {
            // Nothing of the kind running here at all, caught or not: say that, rather than that
            // you've caught everything around you (what a tester in Bydgoszcz was told, #38).
            // Your actual position, even outside Warsaw: that's the case to explain.
            let around = fix.recent(maxAge: 300)?.coordinate ?? mapCenter
            let running = around.map { a in
                live.snapshot?.nearby(lat: a.latitude, lon: a.longitude, within: Wanted.radius)
                    .contains { targets.kind == nil || $0.vehicle.kind == targets.kind } ?? true
            } ?? true
            if !running, let around {
                let center = Self.warsaw.center
                if Geo.km((around.latitude, around.longitude), (center.latitude, center.longitude)) > Self.feedReach {
                    return MessageCard(icon: "map", title: String(localized: "Nothing runs near you"),
                                       text: String(localized: "TABOR follows Warsaw's buses and trams. Pan over to Warsaw, or pick a filter to hunt across the whole city."),
                                       action: (String(localized: "Show Warsaw"), {
                                           following = false
                                           facing = false
                                           withAnimation(.easeInOut(duration: 0.7)) { position = .region(Self.warsaw) }
                                       }))
                }
                let title = switch targets.kind {
                case nil: String(localized: "Nothing within 3 km")
                case .bus: String(localized: "No buses within 3 km")
                case .tram: String(localized: "No trams within 3 km")
                }
                return MessageCard(icon: "location.magnifyingglass", title: title, text: String(localized: "Nothing running within 3 km right now."))
            }
            let title = switch (filter, targets.kind) {
            case (.newModels, nil): String(localized: "No models you're missing within 3 km")
            case (.newModels, .bus): String(localized: "No bus models you're missing within 3 km")
            case (.newModels, .tram): String(localized: "No tram models you're missing within 3 km")
            case (.uncaught, nil): String(localized: "No uncaught vehicles within 3 km")
            case (.uncaught, .bus): String(localized: "No uncaught buses within 3 km")
            case (.uncaught, .tram): String(localized: "No uncaught trams within 3 km")
            case (.everything, nil): String(localized: "Nothing within 3 km")
            case (.everything, .bus): String(localized: "No buses within 3 km")
            case (.everything, .tram): String(localized: "No trams within 3 km")
            case (.starred, _): String(localized: "None of your starred models is out")
            }
            let text = switch (filter, targets.kind) {
            case (.newModels, _): String(localized: "Everything running around here is a model you have. Switch to Uncaught for more of them.")
            case (.everything, _), (.starred, _): String(localized: "Nothing running within 3 km right now.")
            case (.uncaught, nil): String(localized: "Every vehicle running around here is already in your book.")
            case (.uncaught, .bus): String(localized: "Every bus running around here is already in your book.")
            case (.uncaught, .tram): String(localized: "Every tram running around here is already in your book.")
            }
            return MessageCard(icon: "checkmark.seal.fill", title: title, text: text)
        }
        return nil
    }

    // MARK: - State

    private var hasFix: Bool { here != nil }

    /// Where you are, when it's somewhere the feed covers. From further away (a tester in
    /// Bydgoszcz), HUNT works as it does without a fix: around where you're looking, with
    /// distances from there, rather than measuring 230 km to every bus.
    private var here: CLLocationCoordinate2D? {
        guard let c = fix.recent(maxAge: 300)?.coordinate else { return nil }
        let center = Self.warsaw.center
        return Geo.km((c.latitude, c.longitude), (center.latitude, center.longitude)) <= Self.feedReach ? c : nil
    }

    private var statusColor: Color {
        switch live.status {
        case .live: Palette.green
        case .loading, .idle, .late: Palette.yellow
        case .noKey, .error: Palette.red
        }
    }

    private var statusText: String {
        switch live.status {
        case .noKey: String(localized: "NO KEY")
        case .idle, .loading: String(localized: "CONNECTING")
        case .error: live.fresh(maxAge: 120) == nil ? String(localized: "OFFLINE") : String(localized: "RETRYING")
        case .live: String(localized: "LIVE")
        case .late: String(localized: "RUNNING LATE")
        }
    }

    /// Every uncaught vehicle out right now, anywhere (caught ones too in the ALL view);
    /// distances from you when there's a fix.
    private func cityWide(_ newer: LiveSnapshot? = nil) -> [WantedPin] {
        guard let snapshot = newer ?? live.snapshot else { return [] }
        let user = here
        let from = user ?? mapCenter ?? Self.warsaw.center
        if let line = targets.line {
            return Wanted.onLine(line, snapshot: snapshot, catalog: catalog, caught: caught,
                                 lat: from.latitude, lon: from.longitude, from: user.map { ($0.latitude, $0.longitude) })
        }
        return Wanted.anywhere(snapshot: snapshot, catalog: catalog, caught: caught,
                               lat: from.latitude, lon: from.longitude,
                               from: user.map { ($0.latitude, $0.longitude) }, includeCaught: withCaught)
    }


    /// The vehicle's own catches, for the Live Activity's sticker: asked of the store at the
    /// tap, since HUNT keeps only the book's counts.
    private func inBook(_ pin: WantedPin) -> [Sighting] {
        let number = pin.vehicle.number, modelId = pin.model.id
        return (try? context.fetch(FetchDescriptor<Sighting>(predicate: #Predicate { $0.number == number && $0.modelId == modelId }))) ?? []
    }

    private func recompute(animated: Bool, deferFrame: Bool = false) {
        // Wait for the local shapes only. The daily download can arrive much later.
        guard turn.active, routes.checkedDisk else { return }
        recomputeTask?.cancel()
        recomputeTask = Task { @MainActor in
            if deferFrame || !computedOnce { await Task.yield() }
            guard !Task.isCancelled, turn.active else { return }
            fix.take(location)
            centerOnceOnYou()

            let bookState = BookState.shared
            let currentBookKey = bookState.ready ? bookState.huntKey : nil
            let needsBook = !bookRead || (currentBookKey != nil && bookKey != currentBookKey)
            var recordsToCount: [SightingRecord]?
            var resolvedStats = caught
            if needsBook {
                if let currentBookKey, let cached = bookState.cachedHuntStats(for: currentBookKey) {
                    resolvedStats = cached
                    caught = cached
                    bookRead = true
                    bookKey = currentBookKey
                } else {
                    recordsToCount = bookState.ready ? bookState.rows.map(\.record)
                        : ((try? context.fetch(FetchDescriptor<Sighting>())) ?? []).map(\.record)
                }
            }

            let user = here
            guard let snapshot = service.snapshot, let center = mapCenter ?? user else {
                live.take(service)
                if let recordsToCount {
                    let stats = await Task.detached(priority: .userInitiated) {
                        CollectionStats(sightings: recordsToCount)
                    }.value
                    guard !Task.isCancelled, turn.active else { return }
                    if let currentBookKey { bookState.storeHuntStats(stats, for: currentBookKey) }
                    caught = stats
                    bookRead = true
                    bookKey = currentBookKey
                }
                return
            }

            let region = mapRegion ?? position.region
            let picked = targets
            let currentFilter = filter
            let currentStarred = starred
            let includeCaught = withCaught
            let filtered = picked.isCityWide || currentFilter == .starred
            let currentFocusId = focusId
            let currentSelectedId = selectedId
            let trails = service.trails
            let routeBook = routes.book
            let catalog = catalog
            let now = Date()
            let userCoord = user.map { ($0.latitude, $0.longitude) }
            let centerCoord = (center.latitude, center.longitude)
            let regionCenter = region.map { ($0.center.latitude, $0.center.longitude) }
            let regionSpan = region.map { ($0.span.latitudeDelta, $0.span.longitudeDelta) }
            let glideLimit = Self.glideLimit
            let fineLimit = regionSpan.map { fineLimit(across: $0.1) } ?? 0

            let result = await Task.detached(priority: .userInitiated) {
                let stats: CollectionStats
                if let recordsToCount {
                    stats = CollectionStats(sightings: recordsToCount)
                } else {
                    stats = resolvedStats
                }

                // Half the visible diagonal, and never less than the 3 km the list needs.
                let visible: Double = if let rc = regionCenter, let rs = regionSpan {
                    Geo.km((rc.0 - rs.0 / 2, rc.1 - rs.1 / 2), (rc.0 + rs.0 / 2, rc.1 + rs.1 / 2)) * 500
                } else { 0 }

                let fromCoord = userCoord ?? centerCoord
                var next: [WantedPin]
                if filtered {
                    let all: [WantedPin] = if let line = picked.line {
                        Wanted.onLine(line, snapshot: snapshot, catalog: catalog, caught: stats,
                                      lat: fromCoord.0, lon: fromCoord.1, from: userCoord)
                    } else {
                        Wanted.anywhere(snapshot: snapshot, catalog: catalog, caught: stats,
                                        lat: fromCoord.0, lon: fromCoord.1, from: userCoord, includeCaught: includeCaught)
                    }
                    next = all.filter { picked.matches($0) }
                } else {
                    next = Wanted.pins(snapshot: snapshot, catalog: catalog, caught: stats,
                                       lat: centerCoord.0, lon: centerCoord.1, within: max(Wanted.radius, visible),
                                       from: userCoord, includeCaught: includeCaught)
                }

                // Panned away from you: make sure what's around you still feeds the list.
                if !filtered, let userCoord, Geo.km(userCoord, centerCoord) * 1000 > visible {
                    let ids = Set(next.map(\.id))
                    next += Wanted.pins(snapshot: snapshot, catalog: catalog, caught: stats,
                                        lat: userCoord.0, lon: userCoord.1, from: userCoord, includeCaught: includeCaught)
                        .filter { !ids.contains($0.id) }
                }

                func searched(_ id: String) -> WantedPin? {
                    guard let v = snapshot.vehicles.first(where: { "\($0.kind.rawValue)#\($0.number)" == id }) else { return nil }
                    return Wanted.pins(snapshot: LiveSnapshot(vehicles: [v], fetched: snapshot.fetched), catalog: catalog,
                                       caught: stats, lat: v.latitude, lon: v.longitude, within: 10,
                                       from: userCoord, includeCaught: true).first
                }

                // The vehicle picked from the search, wherever it is and whether or not you have it.
                if let currentFocusId, !next.contains(where: { $0.id == currentFocusId }), let pin = searched(currentFocusId) {
                    next.append(pin)
                }
                // The selected vehicle too, while it's still running: a stop picked far down its route
                // takes the map well away from it, and dropping it there closed the card (#73).
                if let currentSelectedId, !next.contains(where: { $0.id == currentSelectedId }), let pin = searched(currentSelectedId) {
                    next.append(pin)
                }

                let shownPins = next.filter { pin in
                    let wanted = switch currentFilter {
                    case .uncaught: pin.kind != .caught
                    case .newModels: pin.kind == .newModel
                    case .everything: true
                    case .starred: currentStarred.contains(pin.model.id)
                    }
                    return ((wanted || pin.wrap != nil || picked.line != nil) && picked.matches(pin)) || pin.id == currentFocusId
                }
                let onMapPins: [WantedPin] = if let rc = regionCenter, let rs = regionSpan {
                    shownPins.filter { p in
                        p.id == currentSelectedId || (abs(p.vehicle.latitude - rc.0) < rs.0 && abs(p.vehicle.longitude - rc.1) < rs.1)
                    }
                } else {
                    shownPins
                }
                let rest = onMapPins.filter { $0.id != currentSelectedId }
                let loneSelected = onMapPins.filter { $0.id == currentSelectedId }.map { PinGroup(lead: $0, pins: [$0]) }
                let merged = regionSpan.map { Wanted.group(rest, across: $0.1, fineLimit: fineLimit) }
                let grouped = (merged?.groups ?? rest.map { PinGroup(lead: $0, pins: [$0]) }) + loneSelected
                let lone = grouped.filter { $0.pins.count == 1 }.map(\.lead)

                func near(_ pin: WantedPin, screens: Double) -> Bool {
                    guard let rc = regionCenter, let rs = regionSpan else { return true }
                    return abs(pin.vehicle.latitude - rc.0) < rs.0 * screens / 2
                        && abs(pin.vehicle.longitude - rc.1) < rs.1 * screens / 2
                }

                var placed: [String: RouteMatch] = [:]
                var coordinates: [String: MapCoord] = [:]
                if let routeBook {
                    for pin in lone where pin.id == currentSelectedId || near(pin, screens: 2) {
                        guard let m = Self.match(pin, book: routeBook, trails: trails) else { continue }
                        placed[pin.id] = m
                        let ahead = m.advanced(by: now.timeIntervalSince(pin.vehicle.time), stopped: trails.isStopped(pin.id))
                        coordinates[pin.id] = MapCoord(ahead.coordinate)
                    }
                }
                let wraps = Wanted.wrapsOut(snapshot: snapshot, catalog: catalog, caught: stats,
                                            lat: fromCoord.0, lon: fromCoord.1, from: userCoord)
                let shouldGlide = animated && lone.count(where: { near($0, screens: 1) }) <= glideLimit
                return (stats: stats, next: next, placed: placed, coordinates: coordinates, wraps: wraps, shouldGlide: shouldGlide,
                        fine: merged?.fine ?? false)
            }.value

            guard !Task.isCancelled, turn.active, snapshot.fetched == service.snapshot?.fetched else { return }

            if recordsToCount != nil {
                if let currentBookKey { bookState.storeHuntStats(result.stats, for: currentBookKey) }
                caught = result.stats
                bookRead = true
                bookKey = currentBookKey
            }
            live.take(service)
            lastRouteFeed = routeBook?.feed
            computedOnce = true
            matches = result.placed
            if wrapsOut != result.wraps { wrapsOut = result.wraps }

            if fine != result.fine { fine = result.fine }
            if let regionSpan { turn.cell = Wanted.cell(across: regionSpan.1) }
            let pinsChanged = pins != result.next
            let coordsChanged = nowCoordinates != result.coordinates
            if pinsChanged || coordsChanged {
                if result.shouldGlide {
                    withAnimation(.easeInOut(duration: 1.2)) {
                        if pinsChanged { pins = result.next }
                        if coordsChanged { nowCoordinates = result.coordinates }
                        tick = Date()
                    }
                } else {
                    if pinsChanged { pins = result.next }
                    if coordsChanged { nowCoordinates = result.coordinates }
                }
            }
            if let selectedId, !result.next.contains(where: { $0.id == selectedId }) { self.selectedId = nil }
            updateWholeRoute()
            // The feed is in: open the vehicle waiting for it, or give up if it's not running.
            if let pendingFocus {
                self.pendingFocus = nil
                if let pin = result.next.first(where: { $0.id == pendingFocus }) { return select(pin) }
            }
            // Following the selected vehicle and it's leaving the open part above the card: catch up,
            // keeping the zoom. Not after you've moved the map yourself.
            if following, let selectedId, let pin = result.next.first(where: { $0.id == selectedId }), let region = mapRegion,
               let target = self.region(showing: pin.coordinate),
               abs(target.center.latitude - region.center.latitude) > region.span.latitudeDelta * 0.2
                || abs(target.center.longitude - region.center.longitude) > region.span.longitudeDelta * 0.3 {
                withAnimation(.easeInOut(duration: 1.2)) { position = .region(target) }
            }
            TabTiming.mark("huntPins")
        }
    }

    /// The straight-line guess from its trail, checked against its route when there is one:
    /// heading for you but turning off first isn't coming your way, and far off its route it
    /// could be going anywhere.
    private func motion(of pin: WantedPin) -> Motion? {
        guard let here else { return nil }
        let guess = live.trails.motion(pin.id, lat: here.latitude, lon: here.longitude)
        guard let match = routeMatch(pin) else { return isOffRoute(pin) ? .offRoute : guess }
        return match.motion(fallback: guess, lat: here.latitude, lon: here.longitude)
    }

    private func isOffRoute(_ pin: WantedPin) -> Bool {
        let v = pin.vehicle
        guard !v.line.isEmpty, let book = routes.book else { return false }
        return book.isOffRoute(line: v.line, kind: v.kind,
                               position: LiveTrails.Point(latitude: v.latitude, longitude: v.longitude, time: v.time))
    }

    private func routeMatch(_ pin: WantedPin) -> RouteMatch? {
        if let m = matches[pin.id] { return m }
        guard let book = routes.book else { return nil }
        return Self.match(pin, book: book, trails: live.trails)
    }

    private nonisolated static func match(_ pin: WantedPin, book: RouteBook, trails: LiveTrails) -> RouteMatch? {
        let v = pin.vehicle
        guard !v.line.isEmpty else { return nil }
        return book.match(line: v.line, kind: v.kind, trail: trails.trail(pin.id),
                          position: LiveTrails.Point(latitude: v.latitude, longitude: v.longitude, time: v.time))
    }

    /// Worked out when the vehicle or the feed changes, not on every pass of the body.
    private func updateWholeRoute() {
        var next: WholeRoute?
        if showsWholeRoute, let selectedId, let pin = pins.first(where: { $0.id == selectedId }),
           let book = routes.book, routeMatch(pin) == nil {
            let v = pin.vehicle
            next = WholeRoute(ways: book.ways(line: v.line, kind: v.kind,
                                              position: LiveTrails.Point(latitude: v.latitude, longitude: v.longitude, time: v.time)))
        }
        if wholeRoute != next { withAnimation(.easeInOut(duration: 0.3)) { wholeRoute = next } }
    }

    /// Lets the map draw before the first pins land on it. SwiftUI's map doesn't say when its
    /// tiles are in: its first camera report, and a moment more, is as close as it gets. Never
    /// longer than a second and a half in all.
    private func waitForMap() async {
        guard !mapReady else { return }
        for _ in 0..<20 where turn.camera == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(450))
        if !Task.isCancelled { mapReady = true }
    }

    /// Where it probably is right now: its route match slid forward by the fix's age.
    private func advanced(_ pin: WantedPin, at date: Date) -> RouteMatch? {
        routeMatch(pin)?.advanced(by: date.timeIntervalSince(pin.vehicle.time), stopped: live.trails.isStopped(pin.id))
    }

    /// TRACK on the card. It only works while the vehicle is coming your way (it counts down to
    /// your stop); otherwise it's greyed out and says why, so the button never just goes missing.
    private func trackButton(_ pin: WantedPin) -> PinCard.Track {
        if track.isTracking(pin) { return PinCard.Track(state: .on) { track.stop() } }
        guard track.enabled else {
            return PinCard.Track(state: .off(String(localized: "Live Activities are off for TABOR. Turn them on in Settings › TABOR to track it.")))
        }
        guard let here else {
            return PinCard.Track(state: .off(String(localized: "Track counts down to your stop, so it needs your location.")))
        }
        let motion = motion(of: pin)
        guard motion == .approaching, let m = creeping(pin) ?? routeMatch(pin),
              let plan = TrackPlan.make(match: m, lat: here.latitude, lon: here.longitude) else {
            let why = switch motion {
            case nil: String(localized: "Still watching which way it goes. Track works once it's coming your way.")
            case .offRoute: String(localized: "It's off its line's route (a depot run or a detour), so there's no stop to count down to.")
            default: String(localized: "Track works once it's coming your way: it counts down to your stop.")
            }
            return PinCard.Track(state: .off(why))
        }
        return PinCard.Track(state: .ready) { track.start(pin, plan: plan, sightings: inBook(pin)) }
    }

    /// A bell in the stop list (#96): counts down to that stop rather than the one by you, so it
    /// works on your way there, wherever you are now. Says why when it can't.
    private func trackTo(_ pin: WantedPin, stop: RouteStop) -> String? {
        guard track.enabled else {
            return String(localized: "Live Activities are off for TABOR. Turn them on in Settings › TABOR to track it.")
        }
        if motion(of: pin) == .offRoute {
            return String(localized: "It's off its line's route (a depot run or a detour), so there's no stop to count down to.")
        }
        guard let m = creeping(pin) ?? routeMatch(pin), let plan = TrackPlan.make(match: m, stop: stop) else {
            return String(localized: "It's already at that stop or past it.")
        }
        track.start(pin, plan: plan, sightings: inBook(pin))
        return nil
    }

    /// The selected vehicle, moved on to the last tick.
    private func creeping(_ pin: WantedPin) -> RouteMatch? { advanced(pin, at: tick) }

    /// Moves the selected pin along its route between polls, but only in steps you'd see: a few
    /// points on screen at the current zoom, so zoomed out it hardly ticks at all. Each step is
    /// a short glide rather than non-stop animation, which would keep the map redrawing at full
    /// frame rate, and a stopped vehicle (or one already at its next stop) doesn't tick.
    private func creep() async {
        while !Task.isCancelled, let id = selectedId {
            // No steps while the stop list scrolls (#74); the next one catches up.
            if stopScroll.active {
                try? await Task.sleep(for: .seconds(0.5))
                continue
            }
            var wait = 2.0
            if let pin = pins.first(where: { $0.id == id }), let now = creeping(pin), now.speed >= 0.5,
               !live.trails.isStopped(id), let region = mapRegion {
                // Metres per screen point, across a phone-width map.
                let perPoint = region.span.longitudeDelta * 111_320 * cos(region.center.latitude * .pi / 180) / 400
                wait = min(max(Self.creepStep * perPoint / now.speed, 1), 10)
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let later = advanced(pin, at: Date()), later.along - now.along > 1 else { continue }
                withAnimation(.easeInOut(duration: 0.4)) { tick = Date() }
                continue
            }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private func stopsScrolling(_ on: Bool) {
        stopScroll.active = on
        guard !on, stopScroll.missed else { return }
        stopScroll.missed = false
        recompute(animated: true)
    }

    /// Screen points a creeping pin moves per step.
    private static let creepStep = 4.0

    /// From the list: select the pin and fly to it.
    private func select(_ pin: WantedPin) {
        withAnimation(.snappy) { selectedId = pin.id }
        following = true
        // Beside a side panel: about as close, in the middle of the map you can see.
        if framed, let region = region(fitting: [(pin.vehicle.latitude, pin.vehicle.longitude)], minSpan: 0.015) {
            withAnimation(.easeInOut(duration: 0.6)) { position = .region(region) }
            return
        }
        withAnimation(.easeInOut(duration: 0.6)) {
            position = .camera(MapCamera(centerCoordinate: pin.coordinate, distance: 1800))
        }
    }
}

// MARK: - Map view

/// A line's streets both ways, drawn whole.
private struct WholeRoute: Equatable {
    /// The shapes it's made of. They only change with the routes file, so ids compare enough.
    private let ids: [String]
    let paths: [[CLLocationCoordinate2D]]
    /// Where it starts and ends.
    let ends: [RouteStop]
    /// "Gocław ↔ Metro Wilanowska"
    let title: String

    init?(ways: [RouteShape]) {
        guard let usual = ways.first, let first = usual.stops.first, let last = usual.stops.last else { return nil }
        ids = ways.map(\.id)
        paths = ways.map { $0.points.map(CLLocationCoordinate2D.init) }
        let loop = first.name == last.name
        ends = loop ? [first] : [first, last]
        title = loop ? first.name : "\(first.name) \(ways.count > 1 ? "↔" : "→") \(last.name)"
    }

    static func == (a: WholeRoute, b: WholeRoute) -> Bool { a.ids == b.ids }
}

/// Isolated `Equatable` wrapper around `Map` so toggling `onScreen` (entering or leaving HUNT) or
/// updating unrelated overlay state (search, sheets, card geometry, status pill) never sends the
/// map's annotations through `_MapKit_SwiftUI`'s diffing pass.
private struct HuntMapView: View, Equatable {
    nonisolated static func == (a: HuntMapView, b: HuntMapView) -> Bool {
        a.selectedId == b.selectedId
            && a.groups == b.groups
            && a.selectedPin == b.selectedPin
            && a.selectedTick == b.selectedTick
            && a.liveFetched == b.liveFetched
            && a.nowCoordinates == b.nowCoordinates
            && a.starred == b.starred
            && a.routeOpen == b.routeOpen
            && a.wholeRoute == b.wholeRoute
            && a.namedStops == b.namedStops
            && a.yourStop == b.yourStop
            && a.satellite == b.satellite
    }

    // Map observes the binding directly. View equality can run off the main actor.
    @Binding var position: MapCameraPosition
    let selection: Binding<String?>
    let selectedId: String?
    let groups: [PinGroup]
    let selectedPin: WantedPin?
    let selectedNow: RouteMatch?
    let selectedTick: Date?
    let liveFetched: Date?
    let trails: LiveTrails
    let nowCoordinates: [String: MapCoord]
    let starred: StarredModels
    let routeOpen: Bool
    let wholeRoute: WholeRoute?
    let namedStops: Bool
    let yourStop: RouteStop?
    let satellite: Bool
    let turn: MapTurn
    let onSelectedIdChanged: (String?) -> Void

    var body: some View {
        Map(position: $position, interactionModes: .all, selection: selection) {
            if let pin = selectedPin {
                // Which way it's going isn't clear yet: its whole line, plain and solid, so it
                // doesn't read as the dotted forecast that takes over.
                if let wholeRoute {
                    ForEach(wholeRoute.paths.indices, id: \.self) { i in
                        MapPolyline(coordinates: wholeRoute.paths[i])
                            .stroke(pin.accent.mix(with: Palette.bg, by: 0.15),
                                    style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                    ForEach(wholeRoute.ends, id: \.self) { stop in
                        Annotation(stop.name, coordinate: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude),
                                   anchor: .center) {
                            StopName(text: stop.name, accent: pin.accent)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                        .annotationTitles(.hidden)
                    }
                }
                // Its recent path, fading out behind it: along the streets once it's on its route.
                let fixes = trails.trail(pin.id)
                let path = selectedNow.map { $0.trail(fixes).map(CLLocationCoordinate2D.init) }
                    ?? fixes.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } + [pin.coordinate]
                // MapKit won't draw a gradient along a line: fade it one segment at a time.
                ForEach(0..<max(0, path.count - 1), id: \.self) { i in
                    MapPolyline(coordinates: [path[i], path[i + 1]])
                        .stroke(pin.accent.opacity(0.25 + 0.75 * Double(i + 1) / Double(path.count - 1)),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                // Where it goes next: a dotted line along its route to the next few stops (to
                // the end of its run with the route open), fainter the further ahead, and
                // lighter than the solid trail behind it since it's a forecast. Stops are white
                // beads, as on a transit map, so they don't read as more of the dots.
                if let now = selectedNow {
                    let ahead = routeOpen ? now.remaining : now.upcoming(stops: 4).stops
                    let legs = Self.legs(of: now, to: ahead)
                    ForEach(legs.indices, id: \.self) { i in
                        MapPolyline(coordinates: legs[i])
                            .stroke(pin.accent.opacity(Self.aheadOpacity(i)),
                                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [0.01, 5.5]))
                    }
                    // On the line rather than at the platform, a few metres off it.
                    ForEach(Array(ahead.enumerated()), id: \.offset) { i, stop in
                        Annotation(stop.label, coordinate: CLLocationCoordinate2D(now.shape.coordinate(at: stop.along)),
                                   anchor: .center) {
                            // The last stop of its run: a square, like a line's end on a transit map.
                            let terminus = now.end != nil && stop == now.shape.stops.last
                            RoundedRectangle(cornerRadius: terminus ? 2 : 3.5, style: .continuous)
                                .fill(stop == yourStop ? Palette.yellow : Palette.ink)
                                .overlay(RoundedRectangle(cornerRadius: terminus ? 2 : 3.5, style: .continuous)
                                    .strokeBorder(Palette.bg, lineWidth: 1.5))
                                .frame(width: terminus ? 9 : 7, height: terminus ? 9 : 7)
                                .opacity(terminus || stop == yourStop ? 1 : Self.aheadOpacity(i))
                                // Beside the bead, so the bead stays on the line.
                                .overlay(alignment: .leading) {
                                    if namedStops {
                                        StopName(text: stop.label, accent: stop == yourStop ? Palette.yellow : pin.accent)
                                            .fixedSize()
                                            .offset(x: terminus ? 15 : 13)
                                            .transition(.opacity)
                                    }
                                }
                                .animation(.easeInOut(duration: 0.2), value: namedStops)
                                .accessibilityHidden(true)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
            // Drawn here rather than MapKit's own dot, which only shows which way you face
            // while the map follows your heading.
            UserAnnotation(anchor: .center) { _ in YouDot(turn: turn) }
            // Rarest on top: SwiftUI draws later annotations above earlier ones.
            ForEach(groups.reversed()) { g in
                if g.pins.count == 1 {
                    Annotation(g.lead.model.name(of: g.lead.vehicle.number), coordinate: mapCoordinate(g.lead), anchor: .bottom) {
                        WantedPinView(pin: g.lead, selected: g.id == selectedId, starred: starred.contains(g.lead.model.id),
                                      travel: trails.heading(g.lead.id), turn: turn)
                    }
                    .tag(g.id)
                    .annotationTitles(.hidden)
                } else {
                    Annotation("\(g.pins.count) vehicles", coordinate: CLLocationCoordinate2D(latitude: g.latitude, longitude: g.longitude),
                               anchor: .center) {
                        GroupBubble(group: g)
                    }
                    .tag(g.id)
                    .annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(satellite
                  ? .hybrid(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: false)
                  : .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControls {}
        .environment(\.colorScheme, .dark)
        // MapKit keeps the camera handlers with old annotations. Capture only the
        // live camera state here, or every pan holds on to another set of pins and trails.
        .onMapCameraChange(frequency: .continuous) { [turn] ctx in
            if turn.active { turn.update(ctx.camera) }
        }
        .onMapCameraChange(frequency: .onEnd) { [turn] ctx in turn.ended.send(ctx) }
        .onChange(of: selectedId) { _, id in onSelectedIdChanged(id) }
    }

    private func mapCoordinate(_ pin: WantedPin) -> CLLocationCoordinate2D {
        if pin.id == selectedId, let selectedNow { return CLLocationCoordinate2D(selectedNow.coordinate) }
        return nowCoordinates[pin.id]?.cl ?? pin.coordinate
    }

    /// Leg by leg, the route ahead fades.
    private static func aheadOpacity(_ leg: Int) -> Double { max(0.35, 0.95 - 0.2 * Double(leg)) }

    /// The path ahead cut at each stop, so each leg can fade a little more.
    private static func legs(of match: RouteMatch, to stops: [RouteStop]) -> [[CLLocationCoordinate2D]] {
        var from = match.along
        return stops.map { stop in
            defer { from = stop.along }
            return match.shape.path(from: from, to: stop.along).map(CLLocationCoordinate2D.init)
        }.filter { $0.count >= 2 }
    }
}

// MARK: - Pieces

private extension CLLocationCoordinate2D {
    init(_ c: (latitude: Double, longitude: Double)) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

private extension WantedPin {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: vehicle.latitude, longitude: vehicle.longitude) }

    var accent: Color { wrap != nil ? Palette.foilInk : model.tier.mapColor }

    /// "LEAVING 30 NOV" while its batch's last day is ahead, "LAST RUNS" once it's past or the
    /// city's list has dropped it.
    var departureTag: String? {
        if lastRuns { return String(localized: "LAST RUNS") }
        guard let until = leaving.flatMap(Leaving.date) else { return nil }
        return String(localized: "LEAVING \(until.formatted(.dateTime.day().month(.abbreviated).locale(.app)).uppercased(with: .app))")
    }

    func subtitle(showDistance: Bool, showKind: Bool = true) -> String {
        [showKind ? vehicle.kind.name : nil, "#\(vehicle.number)", vehicle.line.isEmpty ? nil : String(localized: "LINE \(vehicle.line)"),
         showDistance ? HuntDistance.text(distance) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

enum HuntDistance {
    /// "400 M", "1.2 KM" ("1,2 KM" in Polish).
    static func text(_ metres: Double) -> String {
        metres < 1000 ? "\(Int((metres / 50).rounded()) * 50) M"
            : "\((metres / 1000).formatted(FloatingPointFormatStyle<Double>(locale: .app).precision(.fractionLength(1)))) KM"
    }
}

/// A missing model: a tier-coloured tag with the line it's running on.
/// Up close: a tag with the line. Filled for a model new to you, outlined for one you have.
private struct WantedPinView: View {
    let pin: WantedPin
    let selected: Bool
    /// A model you've starred (#88).
    var starred = false
    /// Direction of travel (degrees from north), once the vehicle has been seen moving.
    var travel: Double? = nil
    /// The map's rotation, read here so a turning map redraws only the pins.
    let turn: MapTurn
    private var filled: Bool { pin.kind == .newModel || pin.wrap != nil }
    private var ink: Color { pin.wrap != nil ? Palette.foilDeep : filled ? pin.model.tier.onMapColor : pin.accent }
    /// On screen, 0 = up.
    private var heading: Double? { travel.map { $0 - turn.coarse } }

    /// Screen angle (0 = up, clockwise) to the nearest of eight arrows.
    static func arrow(_ degrees: Double) -> String {
        let names = ["arrow.up", "arrow.up.right", "arrow.right", "arrow.down.right",
                     "arrow.down", "arrow.down.left", "arrow.left", "arrow.up.left"]
        let d = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((d / 45).rounded()) % 8]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if starred {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .heavy))
                        .accessibilityHidden(true)
                }
                Image(systemName: pin.wrap?.symbol ?? (pin.vehicle.kind == .tram ? "tram.fill" : "bus.fill"))
                    .font(.system(size: 9.5, weight: .bold))
                Text(pin.vehicle.line.isEmpty ? String(pin.vehicle.number) : pin.vehicle.line)
                    .font(TaborFont.mono(12.5, 700))
                    .lineLimit(1)
                    .fixedSize()
                if let heading {
                    // One of eight arrows rather than a rotated one: MapKit doesn't re-apply
                    // transforms inside an annotation, so a rotation sticks at its first angle.
                    Image(systemName: Self.arrow(heading))
                        .font(.system(size: 10, weight: .heavy))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(ink)
            .padding(.vertical, 4)
            .padding(.horizontal, 7)
            .background(filled ? pin.accent : Palette.bg.opacity(0.88), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            // Foil, still: a turning one on every tag would redraw the map all the time (#85).
            .background { if pin.wrap != nil { Foil().clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)) } }
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? .white : (filled ? Palette.bg.opacity(0.6) : pin.accent), lineWidth: selected ? 2 : 1.5))
            Triangle()
                .fill(selected ? .white : pin.accent)
                .frame(width: 9, height: 5)
        }
        // Only the selected tag glows. A shadow is drawn again for every tag on every frame of a
        // pan, and with a couple of hundred on screen it stuttered and heated an iPhone 12 (#85).
        .glow(selected ? pin.accent.opacity(filled ? 0.55 : 0.25) : nil, radius: 10)
        .scaleEffect(selected ? 1.18 : 1, anchor: .bottom)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: selected)
        .accessibilityLabel("\(pin.model.tier.name.lowercased()) \(pin.model.name), line \(pin.vehicle.line)")
        .accessibilityAddTraits(.isButton)
    }
}

@Observable
private final class MapTurn {
    let ended = PassthroughSubject<MapCameraUpdateContext, Never>()
    @ObservationIgnored var active = false
    @ObservationIgnored var pending: MapCameraUpdateContext?
    /// The zoom `HuntView.fine` was last decided at (`Wanted.cell`).
    @ObservationIgnored var cell = 0.0
    /// Degrees clockwise from north.
    private(set) var heading: Double = 0
    /// The same in 5° steps, for the pins' arrows (eight of them, 45° apart): a smooth turn
    /// would otherwise redraw every pin on every frame.
    private(set) var coarse: Double = 0
    /// Where the camera is now, to leave the map there when facing ends.
    @ObservationIgnored private(set) var camera: MapCamera?
    /// Where it last came to rest.
    @ObservationIgnored private var settled: MapCamera?
    /// The pins last handed to the map.
    @ObservationIgnored private var groups: [PinGroup] = []

    /// The array from last time when the pins are the same. The map keeps the whole array with
    /// each pin and compares them all on an update: one rebuilt with the same pins was gone
    /// through once per pin, seconds at a time on an iPhone 12. The very same array is equal at once.
    func same(_ new: [PinGroup]) -> [PinGroup] {
        if new != groups { groups = new }
        return groups
    }

    func update(_ camera: MapCamera) {
        self.camera = camera
        if camera.heading != heading { heading = camera.heading }
        let step = (camera.heading / 5).rounded() * 5
        if step != coarse { coarse = step }
    }

    /// Whether the camera came to rest somewhere new, rather than only turning on the spot.
    func moved(_ camera: MapCamera) -> Bool {
        defer { settled = camera }
        guard let settled else { return true }
        let a = settled.centerCoordinate, b = camera.centerCoordinate
        return Geo.km((a.latitude, a.longitude), (b.latitude, b.longitude)) > 0.01
            || abs(camera.distance / settled.distance - 1) > 0.01
    }
}

/// You on the map: Apple's blue dot, with a beam the way the phone points. Like Apple Maps,
/// the beam widens when the compass isn't sure.
private struct YouDot: View {
    let turn: MapTurn
    private static let blue = Color(uiColor: .systemBlue)

    var body: some View {
        ZStack {
            if let heading = LocationService.shared.heading {
                Beam(spread: min(max(heading.accuracy, 20), 60))
                    .fill(RadialGradient(colors: [Self.blue.opacity(0.6), Self.blue.opacity(0)],
                                         center: .center, startRadius: 6, endRadius: 46))
                    .rotationEffect(.degrees(heading.degrees - turn.heading))
            }
            Circle().fill(.white).frame(width: 20, height: 20)
                .shadow(color: .black.opacity(0.35), radius: 3)
            Circle().fill(Self.blue).frame(width: 14, height: 14)
        }
        .frame(width: 92, height: 92)
        .allowsHitTesting(false)
        .accessibilityLabel("You")
    }

    private struct Beam: Shape {
        /// Half the beam's angle, in degrees.
        var spread: Double

        func path(in rect: CGRect) -> Path {
            let c = CGPoint(x: rect.midX, y: rect.midY)
            var p = Path()
            p.move(to: c)
            p.addArc(center: c, radius: rect.width / 2, startAngle: .degrees(-90 - spread), endAngle: .degrees(-90 + spread), clockwise: false)
            p.closeSubpath()
            return p
        }
    }
}

/// Vehicles too close to tell apart at this zoom: their count, in the rarest one's colour,
/// filled if any of them is a model new to you.
private struct GroupBubble: View {
    // Keep only what the bubble draws. The tap looks up the current group by id.
    let count: Int
    let filled: Bool
    let accent: Color
    let ink: Color

    init(group: PinGroup) {
        count = group.pins.count
        filled = group.hasNewModel
        accent = group.lead.accent
        ink = filled ? (group.lead.wrap != nil ? Palette.foilDeep : group.lead.model.tier.onMapColor) : accent
    }

    var body: some View {
        let size = min(38, 22 + sqrt(CGFloat(count)) * 2.5)
        Text("\(count)")
            .font(TaborFont.mono(count > 99 ? 11 : 12.5, 700))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(filled ? accent : Palette.bg.opacity(0.88), in: Circle())
            .overlay(Circle().strokeBorder(filled ? Palette.bg.opacity(0.6) : accent, lineWidth: 1.5))
            .accessibilityLabel("\(count) vehicles here, zoom in")
            .accessibilityAddTraits(.isButton)
    }
}

private extension View {
    @ViewBuilder func glow(_ color: Color?, radius: CGFloat) -> some View {
        if let color { shadow(color: color, radius: radius) } else { self }
    }
}

private struct LegendSwatch: View {
    let filled: Bool
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(filled ? Palette.routeInk : .clear)
                .strokeBorder(Palette.routeInk, lineWidth: 1.5)
                .frame(width: 12, height: 9)
            Mono(text, size: 9.5, color: Palette.sub)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Whether HUNT's stop list is being scrolled. A plain class, so setting it doesn't redraw.
private final class StopScroll {
    var active = false
    /// A feed update came in meanwhile.
    var missed = false
}

/// A selected vehicle's run, stop by stop, drawn like a line on a transit map: the stop it's
/// at or just passed, faded, then every stop to the end, yours marked. Each stop with its
/// platform ("Centrum 06"), so you can tell whether you're waiting on the right side.
private struct StopList: View {
    let route: PinCard.Route
    let accent: Color
    let onStop: (RouteStop) -> Void
    /// The stop TRACK counts down to, its bell filled.
    let tracked: String?
    let onTrack: (RouteStop) -> Void
    let onScrolling: (Bool) -> Void

    private struct Row: Identifiable {
        let stop: RouteStop
        let passed: Bool
        var id: Double { stop.along }
    }

    private static let rowHeight: CGFloat = 28
    @Environment(\.wide) private var wide
    private static let bellWidth: CGFloat = 34

    var body: some View {
        let rows = (route.last.map { [Row(stop: $0, passed: true)] } ?? []) + route.ahead.map { Row(stop: $0, passed: false) }
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        HStack(spacing: 0) {
                            Button { onStop(row.stop) } label: { line(row, first: i == 0, last: i == rows.count - 1) }
                                .buttonStyle(.plain)
                            if row.passed {
                                Color.clear.frame(width: Self.bellWidth)
                            } else {
                                bell(row.stop)
                            }
                        }
                        .id(row.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in onScrolling(phase.isScrolling) }
            .onDisappear { onScrolling(false) }
            // Four and a bit stops at a time: the map above keeps room to show the route. Beside
            // it, in a side panel, there's the screen's height to spare.
            .frame(height: min(CGFloat(rows.count) * Self.rowHeight, Self.rowHeight * (wide ? 9.5 : 4.5)))
            .onAppear {
                // Yours, a couple of rows down from the top so the stops before it show too.
                guard let yours = route.yours,
                      let i = rows.firstIndex(where: { $0.stop == yours }), i > 3 else { return }
                reader.scrollTo(rows[i - 2].id, anchor: .top)
            }
        }
    }

    /// TRACK to this stop, for when you're on your way to it rather than at it (#96).
    private func bell(_ stop: RouteStop) -> some View {
        let on = stop.label == tracked
        return Button { onTrack(stop) } label: {
            Image(systemName: on ? "bell.fill" : "bell")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(on ? Palette.radar : Palette.sub)
                .frame(width: Self.bellWidth, height: Self.rowHeight, alignment: .trailing)
                .hitArea(top: 0, bottom: 0, sides: 8, trailing: 12)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? Text("Stop tracking it") : Text("Track it to \(stop.label) on the Lock Screen"))
    }

    private func line(_ row: Row, first: Bool, last: Bool) -> some View {
        let yours = row.stop == route.yours
        let terminus = last && route.end != nil
        return HStack(spacing: 10) {
            // The line through the stops, the bead on it.
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(first ? .clear : accent.opacity(row.passed ? 0.25 : 0.5))
                    Rectangle().fill(last ? .clear : accent.opacity(0.5))
                }
                .frame(width: 2)
                RoundedRectangle(cornerRadius: terminus ? 2 : 4.5, style: .continuous)
                    .fill(yours ? Palette.yellow : row.passed ? Palette.faint : Palette.ink)
                    .overlay(RoundedRectangle(cornerRadius: terminus ? 2 : 4.5, style: .continuous)
                        .strokeBorder(Palette.card, lineWidth: 2))
                    .frame(width: yours || terminus ? 11 : 9, height: yours || terminus ? 11 : 9)
            }
            .frame(width: 14)
            Text(row.stop.label)
                .font(TaborFont.grotesk(13.5, yours ? 600 : 500))
                .foregroundStyle(yours ? Palette.yellow : row.passed ? Palette.faint : Palette.routeInk)
                .lineLimit(1)
            Spacer(minLength: 6)
            if row.passed {
                if route.atLast { Mono("NOW", size: 9.5, weight: 700, spacing: 0.12, color: accent) }
            } else if yours {
                Mono("YOUR STOP", size: 9.5, weight: 700, spacing: 0.12, color: Palette.yellow)
            } else if terminus, let end = route.end {
                Image(systemName: end.symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.sub)
            }
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the stop on the map")
    }
}

/// A stop's name beside its bead on the map, once zoomed in.
private struct StopName: View {
    let text: String
    let accent: Color

    var body: some View {
        Text(text)
            .font(TaborFont.grotesk(11, 600))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Palette.bg.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(accent.opacity(0.7), lineWidth: 1))
    }
}

private struct PinCard: View {
    let pin: WantedPin
    let owned: Int
    /// This very vehicle in your book, in the ALL view.
    let mine: OwnedVehicle?
    let showDistance: Bool
    /// Which way it's going relative to you; nil until it's been seen moving.
    let motion: Motion?
    /// Its next stops, when it's been placed on its route.
    let nextStops: [String]
    /// Its route ends within those stops, or it's at the last one.
    let ending: (end: RouteEnd, arrived: Bool)?
    /// Its whole run from here, for the stop list.
    let route: Route?
    let routeOpen: Bool
    /// Its line's two ends, until it's been placed on its route.
    let wholeRoute: String?
    let onRoute: () -> Void
    /// A stop tapped in the list: shown on the map.
    let onStop: (RouteStop) -> Void
    let onScrolling: (Bool) -> Void
    /// Follow it on the Lock Screen (#42).
    let track: Track
    /// The stop it's tracked to, when it is.
    let trackedStop: String?
    /// Track it to a stop picked in the list (#96); why not, when it can't.
    let onTrackStop: (RouteStop) -> String?
    let onOpen: () -> Void
    /// Why TRACK is greyed out, shown for a few seconds after tapping it.
    @State private var trackHint: String?

    /// The stop list's rows: where it is, every stop left, and yours among them.
    struct Route {
        /// At or last passed.
        let last: RouteStop?
        let ahead: [RouteStop]
        let yours: RouteStop?
        /// The run ends at the last stop (rather than the street's shape just stopping there).
        let end: RouteEnd?
        /// Standing at `last` rather than between it and the next.
        let atLast: Bool

        init(match: RouteMatch, yours: RouteStop?) {
            last = match.lastStop
            ahead = match.remaining
            self.yours = yours
            end = match.end
            atLast = last.map { match.along - $0.along <= 15 } ?? false
        }
    }

    struct Track {
        enum State: Equatable {
            case ready
            /// Already followed: the button stops it.
            case on
            /// Can't be tracked now, and why.
            case off(String)
        }

        let state: State
        var action: () -> Void = {}
    }
    /// Off to the camera to catch it.
    let onCatch: () -> Void
    let onClose: () -> Void

    /// Where it goes next, in one line: its next stops, and how its route ends once that's
    /// among them. The last stop coming up next, or reached, is said in words.
    private var routeLine: (label: String?, symbol: String?, text: Text)? {
        if let ending, ending.arrived {
            return (nil, ending.end.symbol, Text(ending.end.arrivedText))
        }
        guard !nextStops.isEmpty else {
            return wholeRoute.map { (String(localized: "ROUTE", comment: "HUNT card: the selected vehicle's whole run"), nil, Text(verbatim: $0)) }
        }
        let next = String(localized: "NEXT")
        if let ending, nextStops.count == 1 {
            return (next, nil, Text(ending.end.comingText))
        }
        var text = Text(nextStops.joined(separator: " · "))
        if let ending {
            text = text + Text(" ") + Text(Image(systemName: ending.end.symbol)).foregroundStyle(Palette.sub)
        }
        return (next, nil, text)
    }

    private var motionLine: (text: String, color: Color) {
        motion.map { (text: $0.text, color: $0.color) } ?? (text: String(localized: "WATCHING WHICH WAY IT GOES…"), color: Palette.faint)
    }

    /// The kind, the tier (or the wrap) and, for a vehicle leaving Warsaw, LEAVING or LAST RUNS.
    private func tags(compact: Bool) -> some View {
        HStack(spacing: 7) {
            KindTag(kind: pin.vehicle.kind)
            if let wrap = pin.wrap {
                WrapTag(wrap: wrap, animated: true)
            } else {
                TierPill(tier: pin.model.tier, fleet: pin.model.fleet)
            }
            if let going = pin.departureTag, let info = DepartureInfo.vehicle(pin.model, number: pin.vehicle.number) {
                DepartureInfoButton(info: info) { departureCapsule(going, compact: compact) }
            }
        }
    }

    /// LEAVING 30 NOV or LAST RUNS, or just its hourglass where there's no room.
    private func departureCapsule(_ going: String, compact: Bool) -> some View {
        Group {
            if compact {
                Image(systemName: "hourglass")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Palette.bg)
                    .padding(.horizontal, 2)
            } else {
                Mono(going, size: 10.5, weight: 700, spacing: 0.1, color: Palette.bg)
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .padding(.vertical, 4)
        .padding(.horizontal, 9)
        .background(Palette.hiVis, in: Capsule())
        .accessibilityLabel(Text(verbatim: going))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                // On a 390 pt phone in Polish, OSTATNIE KURSY squeezed AUTOBUS to a sliver: the
                // departure tag gives way to its icon first.
                ViewThatFits(in: .horizontal) {
                    tags(compact: false)
                    tags(compact: true)
                }
                Spacer()
                StarButton(modelId: pin.model.id)
                CloseButton(action: onClose)
            }
            Text(pin.model.name(of: pin.vehicle.number))
                .font(TaborFont.grotesk(24, 700))
                .em(-0.03, size: 24)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Mono(pin.subtitle(showDistance: showDistance, showKind: false), size: 11, weight: 600, color: Palette.routeInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                SeenAgo(time: pin.vehicle.time)
            }
            if showDistance {
                HStack(spacing: 6) {
                    Circle().fill(motionLine.color).frame(width: 6, height: 6)
                    Mono(motionLine.text, size: 11, weight: 600, color: motionLine.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .contentTransition(.opacity)
                }
                .animation(.easeInOut(duration: 0.3), value: motionLine.text)
            }
            if let line = routeLine {
                // Tapping it opens the whole run, stop by stop.
                let opens = !(route?.ahead.isEmpty ?? true)
                Button(action: onRoute) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if routeOpen, let terminus = route?.ahead.last {
                            Mono("ROUTE", size: 10, weight: 700, spacing: 0.12, color: pin.accent)
                            Text("→ \(terminus.name)")
                                .font(TaborFont.grotesk(13, 500))
                                .foregroundStyle(Palette.routeInk)
                                .lineLimit(1)
                        } else {
                            if let label = line.label {
                                Mono(label, size: 10, weight: 700, spacing: 0.12, color: pin.accent)
                            } else if let symbol = line.symbol {
                                Image(systemName: symbol)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(pin.accent)
                            }
                            line.text
                                .font(TaborFont.grotesk(13, 500))
                                .foregroundStyle(Palette.routeInk)
                                .lineLimit(1)
                                .contentTransition(.opacity)
                        }
                        Spacer(minLength: 4)
                        if opens {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Palette.sub)
                                .rotationEffect(.degrees(routeOpen ? 180 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!opens && wholeRoute == nil)
                .animation(.easeInOut(duration: 0.3), value: nextStops)
                .accessibilityElement(children: .combine)
                .accessibilityHint(wholeRoute != nil ? Text("Shows the whole route on the map") : !opens ? Text(verbatim: "") : routeOpen ? Text("Hides the stops") : Text("Shows every stop to the end of its run"))
                if routeOpen, let route, !route.ahead.isEmpty {
                    StopList(route: route, accent: pin.accent, onStop: onStop, tracked: trackedStop,
                             onTrack: trackStop, onScrolling: onScrolling)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            // With the route open the map needs the room more than this line does.
            if !routeOpen {
                Group {
                    if let wrap = pin.wrap, let until = wrap.until {
                        // The sources' plan, not what the photo will show: said as the plan.
                        Text("Due out in its \(wrap.nameDisplay) wrap until \(until.formatted(.dateTime.day().month().locale(.app))). Catch it in it for an edition of its own.")
                    } else if let mine {
                        Text("In your book since \(mine.firstSeen.formatted(.dateTime.day().month().locale(.app))) · seen \(mine.timesSeen)×")
                    } else if pin.lastRuns {
                        Text("On its last runs before it leaves Warsaw for good. Catch it while you can.")
                    } else if let until = pin.leaving.flatMap(Leaving.date) {
                        Text("Its batch leaves Warsaw on \(until.formatted(.dateTime.day().month().locale(.app))). Catch it while you can.")
                    } else if pin.kind == .newModel {
                        Text("Not in your book yet — catching it opens a new page.")
                    } else {
                        Text("You have \(owned) of \(pin.model.progressFleet). This one isn't among them.")
                    }
                }
                .font(TaborFont.grotesk(13))
                .foregroundStyle(pin.wrap != nil ? Palette.foilInk : pin.kind == .newModel ? Palette.greenInk : Palette.sub)
            }
            HStack(spacing: 8) {
                Button(action: onOpen) {
                    HStack(spacing: 6) {
                        Image(systemName: AppTab.book.symbol)
                            .font(.system(size: 12, weight: .bold))
                        Text("Book")
                            .font(TaborFont.grotesk(13.5, 700))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(height: 44)
                    .padding(.horizontal, 12)
                    .background(Palette.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.white.opacity(0.1)))
                }
                .buttonStyle(StickerPressStyle())
                .accessibilityLabel("Open \(pin.model.name) in the book")
                trackButton
                let catchInk = pin.wrap != nil ? Palette.foilDeep : pin.model.tier.onMapColor
                Button(action: onCatch) {
                    HStack(spacing: 6) {
                        Image(systemName: AppTab.catchTab.symbol)
                            .font(.system(size: 13, weight: .bold))
                        Text(String(localized: "CATCH IT").sentenceCased)
                            .font(TaborFont.grotesk(13.5, 700))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(catchInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .padding(.horizontal, 10)
                    .background(pin.accent, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(StickerPressStyle())
                .accessibilityLabel("Open the camera to catch it")
            }
            .padding(.top, 2)
            if let trackHint {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "bell.slash").font(.system(size: 11, weight: .semibold))
                    Text(trackHint).font(TaborFont.grotesk(12.5)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Palette.sub)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .huntCard(radius: 20, stroke: pin.accent.opacity(0.35))
        .task(id: trackHint) {
            guard trackHint != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.snappy) { trackHint = nil }
        }
        // Coming your way now: whatever held it back no longer does.
        .onChange(of: track.state) { if track.state == .ready { trackHint = nil } }
    }

    /// A stop's bell: the tracked one stops it, any other starts (or moves) the track there.
    private func trackStop(_ stop: RouteStop) {
        if stop.label == trackedStop, track.state == .on {
            Haptics.shared.tick()
            track.action()
        } else if let why = onTrackStop(stop) {
            Haptics.shared.nope()
            withAnimation(.snappy) { trackHint = why }
        } else {
            Haptics.shared.tick()
        }
    }

    private var trackButton: some View {
        let on = track.state == .on
        let off: String? = if case .off(let why) = track.state { why } else { nil }
        let ink = on ? Palette.bg : off != nil ? Palette.faint : Palette.radar
        return Button {
            if let off {
                Haptics.shared.nope()
                withAnimation(.snappy) { trackHint = off }
            } else {
                Haptics.shared.tick()
                track.action()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "bell.fill" : "bell")
                    .font(.system(size: 12, weight: .bold))
                Text((on ? String(localized: "TRACKING") : String(localized: "TRACK")).sentenceCased)
                    .font(TaborFont.grotesk(13.5, 700))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .foregroundStyle(ink)
            .frame(height: 44)
            .padding(.horizontal, 11)
            .background(on ? Palette.radar : Palette.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(off != nil ? Color.white.opacity(0.08) : Palette.radar.opacity(0.4)))
        }
        .buttonStyle(StickerPressStyle())
        // Ahead of CATCH IT, which stretches: "OBSERWUJESZ" wrapped in two otherwise. The
        // buttons' padding is tight enough that "ZŁAP GO" still fits beside it.
        .layoutPriority(1)
        .accessibilityLabel(on ? String(localized: "Stop tracking it on the Lock Screen")
                            : off ?? String(localized: "Track it on the Lock Screen until it reaches you"))
        .animation(.snappy, value: track.state)
    }
}

/// How old the position on the map is: the city's feed lags a few seconds behind, and a
/// vehicle that's stopped reporting sits still at its last fix.
private struct SeenAgo: View {
    let time: Date
    /// Past this, the pin may well be somewhere else by now.
    static let stale: TimeInterval = 60
    @Environment(\.tabActive) private var tabActive

    var body: some View {
        if tabActive {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                label(at: ctx.date)
            }
        } else {
            label(at: .now)
        }
    }

    private func label(at date: Date) -> some View {
        let age = max(0, date.timeIntervalSince(time))
        let seconds = Int(age)
        return Mono(age < Self.stale ? "\(seconds) S AGO" : "\(seconds / 60) MIN AGO",
                    size: 10, weight: 600, spacing: 0.08, color: age < Self.stale ? Palette.sub : Palette.faint)
            .lineLimit(1)
            .fixedSize()
    }
}

private extension RouteEnd {
    /// The last stop, coming up next.
    var comingText: String {
        switch self {
        case .depot(let stop): String(localized: "\(stop), then into the depot")
        case .turnsBack(let stop): String(localized: "\(stop), where it turns back")
        case .ends(let stop): String(localized: "\(stop), where its run ends")
        }
    }

    /// At the last stop.
    var arrivedText: String {
        switch self {
        case .depot(let stop): String(localized: "Pulling into \(stop)")
        case .turnsBack(let stop): String(localized: "Turning back at \(stop)")
        case .ends(let stop): String(localized: "End of its run at \(stop)")
        }
    }

    var symbol: String {
        switch self {
        case .depot: "house.fill"
        case .turnsBack: "arrow.uturn.backward"
        case .ends: "flag.checkered"
        }
    }
}

private extension Motion {
    /// On the card.
    var text: String {
        switch self {
        case .approaching: String(localized: "COMING YOUR WAY")
        case .passing: String(localized: "GOING PAST")
        case .leaving: String(localized: "MOVING AWAY")
        case .stopped: String(localized: "STOPPED")
        case .turnsOff: String(localized: "TURNS OFF BEFORE YOU")
        case .offRoute: String(localized: "OFF ITS ROUTE")
        }
    }

    /// Under the distance in a list row.
    var short: String {
        switch self {
        case .approaching: String(localized: "COMING", comment: "Short: vehicle heading towards you")
        case .passing: String(localized: "PASSING", comment: "Short: vehicle going past you")
        case .leaving: String(localized: "AWAY", comment: "Short: vehicle moving away from you")
        case .stopped: String(localized: "STOPPED")
        case .turnsOff: String(localized: "TURNS OFF", comment: "Short: vehicle heading your way, but its route turns before reaching you")
        case .offRoute: String(localized: "OFF ROUTE", comment: "Short: vehicle far from its line's route")
        }
    }

    var color: Color {
        switch self {
        case .approaching: Palette.green
        case .passing, .stopped: Palette.yellow
        case .leaving: Palette.sub
        case .turnsOff, .offRoute: Palette.faint
        }
    }
}

/// The small ✕ on HUNT's cards, with a finger-sized target around it.
private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.sub)
                .frame(width: 30, height: 30)
                .background(Palette.chip, in: Circle())
                .padding(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-7)
        .accessibilityLabel("Close")
    }
}

private struct MessageCard: View {
    let icon: String
    let title: String
    let text: String?
    var action: (String, () -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.sub)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(TaborFont.grotesk(15, 600))
                    .fixedSize(horizontal: false, vertical: true)
                if let text {
                    Text(text)
                        .font(TaborFont.grotesk(13))
                        .foregroundStyle(Palette.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action {
                    Button {
                        Haptics.shared.tick()
                        action.1()
                    } label: {
                        HStack(spacing: 6) {
                            Text(action.0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .font(TaborFont.grotesk(13.5, 600))
                        .foregroundStyle(Palette.radar)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Palette.radar.opacity(0.14), in: Capsule())
                        .overlay(Capsule().stroke(Palette.radar.opacity(0.35)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(RowPressStyle())
                    .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .huntCard()
    }
}

private extension View {
    /// A card floating over the map, drawn to look like the glass around it: its grey and its lit
    /// top edge, but solid. Real glass this big is worked out again on every frame of a pan, and
    /// pins and street names showing through the text made it hard to read.
    func huntCard(radius: CGFloat = 20, stroke: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let rim = LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom)
        return background {
            shape.fill(Color(hex: 0x1C1F22))
                .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
        }
        .overlay(shape.strokeBorder(stroke.map(AnyShapeStyle.init) ?? AnyShapeStyle(rim), lineWidth: 1))
    }

    @ViewBuilder
    func preGlassShadow() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            shadow(color: .black.opacity(0.35), radius: 8, y: 4)
        }
    }

    @ViewBuilder
    func glassContainer(spacing: CGFloat = 8) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}
