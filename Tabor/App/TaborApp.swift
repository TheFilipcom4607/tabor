import LockedCameraCapture
import SwiftData
import SwiftUI

@main
struct TaborApp: App {
    init() {
        LaunchTiming.mark("app")
        HangLog.start()
        ShotFile.prepare()
        // Every launch lands on CATCH: get the camera built while the first screen is.
        CameraModel.shared.prepare { LaunchTiming.mark("configured") }
    }

    var body: some Scene {
        WindowGroup {
            LaunchGate()
                .preferredColorScheme(.dark)
                .windowControlsClearance()
        }
        .modelContainer(TaborStore.container)
    }
}

extension View {
    /// On an iPad, TABOR runs as an iPhone app in a phone-shaped window whose controls (the
    /// three dots) sit over its top-left corner, right where every screen's header is. The
    /// safe area there starts too high, so push it down; iPhones are untouched. Full-screen
    /// covers don't inherit it, so they call this too.
    func windowControlsClearance() -> some View {
        modifier(WindowClearance(iPad: true))
    }

    /// The same for an opened foldable's rounded corners, again inside a NavigationStack: it
    /// starts each page's safe area afresh. (The iPad window's controls aren't over the book.)
    func foldableClearance() -> some View {
        modifier(WindowClearance(iPad: false))
    }
}

private struct WindowClearance: ViewModifier {
    let iPad: Bool
    /// A foldable keeps its status bar in a column down the side when it's opened out wide,
    /// and on its cover screen: its safe area then starts at the very top, and the headers
    /// would sit in the rounded corner.
    @State private var noStatusBar = false

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.top, iPad && UIDevice.current.model.hasPrefix("iPad") ? 26 : noStatusBar ? 16 : 0)
            .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.top < 20 } action: { noStatusBar = $0 }
    }
}

/// Onboarding first, the app after. Someone who already has catches (an existing user, or
/// a restored backup) goes straight in.
struct LaunchGate: View {
    static let onboardedKey = "onboarded"
    @AppStorage(Self.onboardedKey) private var onboarded = false

    var body: some View {
        if onboarded {
            RootView()
                .transition(.opacity)
        } else {
            UnonboardedGate { withAnimation(.easeInOut(duration: 0.35)) { onboarded = true } }
                .transition(.opacity)
        }
    }
}

/// Only attached while `onboarded` is false, so onboarded launches avoid a root `@Query`
/// that would otherwise re-evaluate `LaunchGate` whenever the book changes.
private struct UnonboardedGate: View {
    let finish: () -> Void
    @Query(Self.oneCatch) private var anyCatch: [Sighting]

    private static var oneCatch: FetchDescriptor<Sighting> {
        var d = FetchDescriptor<Sighting>()
        d.fetchLimit = 1
        return d
    }

    var body: some View {
        if !anyCatch.isEmpty {
            RootView()
                .transition(.opacity)
        } else {
            OnboardingView(done: finish)
                .transition(.opacity)
        }
    }
}

enum BookRoute: Hashable {
    case model(String)
    case vehicle(modelId: String, number: Int)
}

@Observable
final class Router {
    var tab: AppTab = .catchTab {
        didSet { opened.insert(tab) }
    }
    /// Tabs opened so far. Updated right with `tab` so `RootView.body` runs once per first open,
    /// not twice through an `.onChange`.
    private(set) var opened: Set<AppTab> = [.catchTab]
    var bookPath: [BookRoute] = []
    /// CATCH checks both the share inbox and Lock Screen folders when either gets a photo.
    var incomingPhotos = 0
    /// A model sent from its page in the book (#45): HUNT frames where it's running, then clears it.
    var huntModel: String?
    /// A running vehicle ("BUS#1998") HUNT centres on and opens, from a Live Activity tap (#61).
    var huntVehicle: String?
    /// Rapid fire's shots waiting to be dealt out: kept here, so leaving CATCH keeps them.
    let burst = BurstQueue()
    /// CATCH goes away on a tab switch. Keep its reads and their results together so
    /// returning can't start a second Finish or leave the cards on the old screen.
    var capturing = false
    var finishing = false
    var draft: CatchDraft?
    var cards: BurstCards?
    var hasReveal: Bool { draft != nil || cards != nil }
    var canCapture: Bool { !capturing && !finishing && !hasReveal }

    /// The Lock Screen camera's session folders, kept from the system's updates: on the first
    /// phone test, checking its list once as the app came up didn't find the shots.
    var lockedFolders: [URL] = []
    /// Folders currently being read in `takePending()`, so `catchLocked()` doesn't yank you
    /// back to CATCH while they're already in flight.
    var readingLockedFolders: Set<URL> = []

    /// Shots from the Lock Screen camera (#107), once the phone is unlocked.
    func catchLocked() {
        guard lockedFolders.contains(where: { !readingLockedFolders.contains($0) && LockedShot.hasShots(in: $0) }) else { return }
        tab = .catchTab
        bookPath.removeAll()
        incomingPhotos += 1
    }

    /// A photo shared to TABOR: catch it on CATCH, like one picked from the library.
    func catchShared() {
        guard !ShareInbox.isEmpty else { return }
        tab = .catchTab
        bookPath.removeAll()
        incomingPhotos += 1
    }

    /// The number just stuck in: its model page scrolls to it, then clears it (#51).
    var landing: Int?
    /// Held while the reveal is still up, so the page scrolls once it's on screen rather than
    /// after a guessed delay.
    private var pendingLanding: Int?

    /// A model's page in the book; after sticking a catch in, scrolled to where it went once
    /// the reveal has gone (`revealGone`, from the reveal's onDisappear).
    func openModel(_ id: String, landing: Int? = nil) {
        tab = .book
        bookPath = [.model(id)]
        pendingLanding = landing
    }

    func revealGone() {
        landing = pendingLanding
        pendingLanding = nil
        revealOpen = false
        revealClosed = Date()
    }

    /// A reveal is on screen: nothing else may be presented over the app meanwhile.
    private(set) var revealOpen = false
    /// When the last one went, so a badge it earned can still count as its moment.
    private(set) var revealClosed: Date?

    func revealShown() { revealOpen = true }

    /// A catch worth asking for a tip on (`SupportAsk`), held until the reveal and any badge
    /// toasts have gone. The first reason wins.
    private(set) var supportPending: SupportAsk.Reason?
    /// The tip sheet, presented from RootView so it's never on top of the reveal.
    var supportSheet: SupportAsk.Reason?

    func askForSupport(_ reason: SupportAsk.Reason) {
        if supportPending == nil { supportPending = reason }
    }

    /// From a badge earned by a catch just made (the badges are worked out once it settles).
    func badgeEarned() {
        guard let revealClosed, Date().timeIntervalSince(revealClosed) < 30 else { return }
        askForSupport(.newBadge)
    }

    func supportAsked() { supportPending = nil }

    /// Its vehicles on HUNT's map. The filter is already set; the book keeps its place.
    func showOnHunt(_ modelId: String) {
        huntModel = modelId
        tab = .hunt
    }

    func showOnHunt(vehicle id: String) {
        huntVehicle = id
        tab = .hunt
    }

    func openVehicle(modelId: String, number: Int) {
        tab = .book
        bookPath = [.model(modelId), .vehicle(modelId: modelId, number: number)]
    }

    /// A page picked in the index beside it, on a wide screen: it takes the place of the one open.
    func pick(_ route: BookRoute) {
        switch route {
        case .model: bookPath = [route]
        case .vehicle(let modelId, _): bookPath = [.model(modelId), route]
        }
    }
}

struct RootView: View {
    @State private var router = Router()
    @State private var badges = BadgeTracker()
    @State private var undo = SightingUndo()
    /// Tabs opened so far live on `router.opened`. They stay alive behind the current one, so
    /// switching back is instant and keeps where you were: HUNT's map and pins, how far down the
    /// book you were, and CATCH's viewfinder controls without rebuilding them on every return.
    @State private var tabBarHeight: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0
    @State private var keyboardOpen = false
    /// An opened foldable: see `EnvironmentValues.wide` and `.tall`.
    @State private var wide = false
    @State private var tall = false
    /// Back from the background, rather than launching: the camera's timing counts from here.
    @State private var wasAway = false
    /// A widget, Live Activity or control sent the app somewhere while it was away. iOS hands
    /// the link over before the app comes to the front, so coming back mustn't undo it.
    @State private var sent = false
    @State private var whatsNew = false
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // Every tab stays alive once opened (CATCH starts/stops the camera on `tabActive`),
            // and is compared by what it's handed (`equatable`), which is next to nothing: as
            // plain views each counted as changed on every pass of this body.
            CatchView(router: router).equatable().tabLayer(on: router.tab == .catchTab)
            if keeps(.hunt) { HuntView().equatable().tabLayer(on: router.tab == .hunt) }
            if keeps(.book) { BookTab(tabBarHeight: tabBarHeight).equatable().tabLayer(on: router.tab == .book) }
            if keeps(.me) { MeView().equatable().tabLayer(on: router.tab == .me) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Folding or unfolding the phone flips it, and every screen lays itself out again.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            wide = WideLayout.isWide(size)
            tall = WideLayout.isTall(size)
        }
        .overlay(alignment: .bottom) {
            if undo.pending != nil {
                UndoToast {
                    let reopen = undo.closedPage
                    Haptics.shared.tick()
                    guard let back = withAnimation(.snappy, { undo.undo(in: context) }) else { return }
                    if reopen { router.openVehicle(modelId: back.modelId, number: back.number) }
                }
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: undo.pending?.id)
        // An inset rather than a stacked row: lists scroll on under the frosted bar.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TabBar(selection: $router.tab, opened: router.opened, bottomSafeArea: bottomSafeArea, keyboardOpen: keyboardOpen) { tab in
                // Like any tab bar: tapping BOOK again goes back to the index.
                if tab == .book, !router.bookPath.isEmpty { router.bookPath.removeAll() }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tabBarHeight = $0 }
        }
        // Measured outside `.safeAreaInset` so it never feeds `tabBarHeight` back into itself:
        // live bottom inset detects the software keyboard, while the background probe ignores
        // `.keyboard` so `bottomSafeArea` stays at the device hardware safe area.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { keyboardOpen = $0 > bottomSafeArea + 40 }
        .background {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .background(Palette.bg.ignoresSafeArea())
        .background { BookChores(badges: badges).equatable() }
        .environment(router)
        .environment(undo)
        .environment(\.wide, wide)
        .environment(\.lowPower, LowPower.shared.on)
        .environment(\.tall, tall)
        // Keep the live feed ticking on every tab, so HUNT opens with trails already drawn.
        .onAppear { LiveFleetService.shared.start(LiveFleetService.appClient) }
        .onChange(of: scenePhase) { old, phase in
            // Back in the app, it's for a shot: CATCH, wherever it was left (a catch leaves it on
            // BOOK), unless a link sent it elsewhere. On the way in, before it's active, so the
            // camera starts in the meantime.
            if old == .background, phase != .background {
                if wasAway, !sent, !router.hasReveal, !router.capturing { LaunchTiming.warm() }
                wasAway = false
                if !sent { router.tab = .catchTab }
            }
            if phase == .active {
                LiveFleetService.shared.start(LiveFleetService.appClient)
                // Shared while TABOR was closed, or the share sheet couldn't open it.
                router.catchShared()
                router.catchLocked()
            }
            if phase == .background {
                LaunchTiming.cancel()
                wasAway = true
                sent = false
                LiveFleetService.shared.stop(LiveFleetService.appClient)
                undo.finish()
            }
        }
        // The Lock Screen / Control Center control lands here.
        .onReceive(NotificationCenter.default.publisher(for: .taborOpenCatch)) { _ in
            router.tab = .catchTab
            // They've found the control on their own: no need to tip them off about it.
            UserDefaults.standard.set(true, forKey: CatchControlTip.seenKey)
        }
        .task {
            for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
                switch update {
                case .initial(let urls): router.lockedFolders = urls
                case .added(let url): if !router.lockedFolders.contains(url) { router.lockedFolders.append(url) }
                case .removed(let url): router.lockedFolders.removeAll { $0 == url }
                }
                // The camera opened and nothing taken: nothing to keep.
                for url in router.lockedFolders where !LockedShot.hasShots(in: url) {
                    try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: url)
                }
                router.catchLocked()
            }
        }
        // REVEAL in the Lock Screen camera, once Face ID lets it through.
        .onContinueUserActivity(NSUserActivityTypeLockedCameraCapture) { _ in router.catchLocked() }
        .onReceive(NotificationCenter.default.publisher(for: .taborOpenHunt)) { _ in
            sent = true
            router.tab = .hunt
            UserDefaults.standard.set(true, forKey: CatchControlTip.seenKey)
        }
        // Widget taps.
        .onOpenURL { url in
            sent = true
            if url == ShareInbox.url { return router.catchShared() }
            switch WidgetLink.target(url) {
            case .book:
                router.tab = .book
                router.bookPath.removeAll()
            case .vehicle(let modelId, let number):
                router.openVehicle(modelId: modelId, number: number)
            case .hunt(let id):
                // A Live Activity, not a widget: nothing to say about the widget tip.
                return router.showOnHunt(vehicle: id)
            case nil:
                return
            }
            // Only a widget on the Home Screen sends these: no need for the widget tip.
            UserDefaults.standard.set(true, forKey: WidgetTip.seenKey)
        }
        .overlay(alignment: .top) {
            if let unlock = badges.current {
                BadgeToast(unlock: unlock) {
                    badges.dismiss()
                    router.tab = .me
                } onDismiss: {
                    badges.dismiss()
                }
                .id(unlock.id)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // The tip sheet, once the reveal and the badge toasts are out of the way: a catch's
        // badges arrive a couple of seconds after it settles, so give them time to start.
        .task(id: router.supportPending) {
            guard let reason = router.supportPending else { return }
            try? await Task.sleep(for: .seconds(3.5))
            for _ in 0..<40 where router.revealOpen || badges.busy {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled else { return }
            router.supportAsked()
            guard !router.revealOpen, !badges.busy, SupportAsks.due else { return }
            SupportAsks.record()
            router.supportSheet = reason
        }
        .sheet(item: $router.supportSheet) { reason in TipSheet(reason: reason) }
        // What's new, once after an update, and never over a catch the app was opened for
        // (a share, the Lock Screen camera): then it waits for the next launch.
        .task {
            guard WhatsNew.due else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, !router.hasReveal, !router.capturing, !router.finishing,
                  router.supportSheet == nil else { return }
            WhatsNew.record()
            whatsNew = true
        }
        .sheet(isPresented: $whatsNew) { WhatsNewSheet() }
        // Not while the camera is starting: none of these is in a hurry.
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            TipJar.shared.start()
            await FleetUpdater.checkIfDue()
        }
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            await Task.detached(priority: .background) { StorageUsage.sweep() }.value
        }
    }

    private func keeps(_ tab: AppTab) -> Bool { router.tab == tab || router.opened.contains(tab) }
}

/// What follows from the book changing: stickers kept small, the lists' pictures made ahead,
/// badges, weather, widgets. A view of its own, with the only whole-book query outside the
/// tabs, so `RootView` holds none: its body runs on every tab switch, and with the book in
/// it each switch went through every catch twice over.
private struct BookChores: View, Equatable {
    nonisolated static func == (a: BookChores, b: BookChores) -> Bool { true }

    let badges: BadgeTracker
    @Query private var sightings: [Sighting]
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router

    @State private var widgetRefresh = 0

    private struct VehicleKey: Hashable {
        let modelId: String
        let number: Int
    }

    private struct ChoresKeys: Equatable {
        let pictureKey: Int
        let recordsKey: Int
        let huntKey: Int
        let bookKey: Int
        let meKey: Int
        let widgetKey: String
    }

    var body: some View {
        let keys = choresKeys
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: keys, initial: true) { _, current in
                BookState.shared.update(huntKey: current.huntKey, bookKey: current.bookKey, meKey: current.meKey)
            }
            // Stickers from before they were kept as HEIC, or from a restored backup: once the
            // first screen has settled.
            .task {
                try? await Task.sleep(for: .seconds(3))
                await TaborStore.compactStickers(sightings, in: context)
            }
            // The lists' small pictures, made ahead of time and out of the way (`ThumbStore`).
            .task(id: keys.pictureKey, priority: .utility) {
                guard await settled() else { return }
                await ThumbStore.fill(VehicleSightings(sightings).smallCopies)
            }
            // Badges: celebrate anything newly earned, and fill in weather for the weather ones.
            // A catch saves more than once in its first seconds (pictures, place, weather): let
            // it settle, then work the rules out off the main thread, which animates the book.
            .task(id: keys.recordsKey) {
                let catalog = Fleet.catalog
                guard await settled() else { return }
                let records = sightings.map(\.record)
                let earned = await Task.detached(priority: .utility) { Achievements.evaluate(records, catalog: catalog) }.value
                guard !Task.isCancelled else { return }
                BookState.shared.storeBadges(earned, for: records)
                if badges.update(earned) { router.badgeEarned() }
                await WeatherService.backfill(sightings, context: context)
            }
            // Refresh the Home / Lock Screen widgets whenever what they show could have changed.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                widgetRefresh += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                widgetRefresh += 1
            }
            .task(id: "\(widgetRefresh)|\(keys.widgetKey)") {
                guard await settled() else { return }
                await WidgetBridge.publish(sightings, key: keys.widgetKey)
                // A tracked vehicle just went into the book: its Live Activity says so and ends.
                TrackService.shared.endCaught(sightings)
            }
    }

    /// Waits for the book to stop changing; false when it changed again meanwhile (the task
    /// was replaced by a newer one).
    private func settled() async -> Bool {
        (try? await Task.sleep(for: .seconds(2))) != nil
    }

    private var choresKeys: ChoresKeys {
        var pictureHasher = Hasher()
        var recordsHasher = Hasher()
        var huntHasher = Hasher()
        var bookHasher = Hasher()
        var meHasher = Hasher()
        var vehicles = Set<VehicleKey>()
        var latest: Sighting?
        var latestDate = Date.distantPast
        var coverIds: [String] = []

        for s in sightings {
            // Each field once: a read goes through SwiftData, and with a big book reading them
            // again for every hash was the biggest part of the launch's work.
            let id = s.id
            let number = s.number
            let modelId = s.modelId
            let date = s.date
            let line = s.line
            let district = s.district
            let street = s.street
            let latitude = s.latitude
            let longitude = s.longitude
            let weatherCode = s.weatherCode
            let temperature = s.temperature
            let stickerFile = s.stickerFile
            let photoFile = s.photoFile
            let cover = s.cover
            let pairedWith = s.pairedWith
            let wrap = s.wrap

            pictureHasher.combine(stickerFile)
            pictureHasher.combine(photoFile)
            pictureHasher.combine(cover)

            recordsHasher.combine(number)
            recordsHasher.combine(modelId)
            recordsHasher.combine(date)
            recordsHasher.combine(line)
            recordsHasher.combine(district)
            recordsHasher.combine(street)
            recordsHasher.combine(latitude)
            recordsHasher.combine(longitude)
            recordsHasher.combine(weatherCode)
            recordsHasher.combine(temperature)
            recordsHasher.combine(stickerFile != nil)
            recordsHasher.combine(pairedWith)
            recordsHasher.combine(wrap)

            huntHasher.combine(number)
            huntHasher.combine(modelId)
            huntHasher.combine(date)
            huntHasher.combine(wrap)

            bookHasher.combine(id)
            bookHasher.combine(number)
            bookHasher.combine(modelId)
            bookHasher.combine(date)
            bookHasher.combine(photoFile)
            bookHasher.combine(stickerFile)
            bookHasher.combine(cover)
            bookHasher.combine(wrap)

            meHasher.combine(id)
            meHasher.combine(number)
            meHasher.combine(modelId)
            meHasher.combine(date)
            meHasher.combine(latitude)
            meHasher.combine(longitude)
            meHasher.combine(street)
            meHasher.combine(district)
            meHasher.combine(line)
            meHasher.combine(photoFile)
            meHasher.combine(stickerFile)
            meHasher.combine(weatherCode)
            meHasher.combine(temperature)
            meHasher.combine(pairedWith)
            meHasher.combine(cover)
            meHasher.combine(wrap)

            vehicles.insert(VehicleKey(modelId: modelId, number: number))
            if latest == nil || latestDate < date {
                latest = s
                latestDate = date
            }
            if cover == true { coverIds.append(id.uuidString) }
        }

        let widgetKey = [
            String(sightings.count),
            String(vehicles.count),
            latest?.id.uuidString,
            latest?.modelId,
            latest.map { String($0.number) },
            latest?.stickerFile,
            latest?.photoFile,
            coverIds.sorted().joined(),
        ].map { $0 ?? "-" }.joined(separator: "|")

        return ChoresKeys(
            pictureKey: pictureHasher.finalize(),
            recordsKey: recordsHasher.finalize(),
            huntKey: huntHasher.finalize(),
            bookKey: bookHasher.finalize(),
            meKey: meHasher.finalize(),
            widgetKey: widgetKey
        )
    }
}

struct BookTab: View, Equatable {
    nonisolated static func == (a: BookTab, b: BookTab) -> Bool { a.tabBarHeight == b.tabBarHeight }

    /// The tab bar's inset stops at the NavigationStack, so each page gets it again here,
    /// or the end of every book list runs under the bar (#43).
    let tabBarHeight: CGFloat
    @Environment(Router.self) private var router
    @Environment(\.wide) private var wide

    var body: some View {
        if wide { split } else { stack }
    }

    private var stack: some View {
        @Bindable var router = router
        return NavigationStack(path: $router.bookPath) {
            BookIndexView()
                .safeAreaPadding(.bottom, tabBarHeight)
                .foldableClearance()
                .navigationDestination(for: BookRoute.self) { page($0) }
        }
    }

    /// An opened foldable: the index down the left and the page picked in it beside, so going
    /// through the book is a tap per model rather than in and back out again. The same path
    /// as on a phone: its first page is the one beside the index, the rest push on top of it.
    private var split: some View {
        let beside = Binding<[BookRoute]>(get: { Array(router.bookPath.dropFirst()) },
                                          set: { router.bookPath = Array(router.bookPath.prefix(1)) + $0 })
        return HStack(spacing: 0) {
            NavigationStack {
                BookIndexView()
                    .safeAreaPadding(.bottom, tabBarHeight)
                    .foldableClearance()
            }
            .frame(width: 380)
            Rectangle().fill(Palette.hairline).frame(width: 1).ignoresSafeArea()
            NavigationStack(path: beside) {
                Group {
                    if case .model(let id) = router.bookPath.first {
                        ModelPageView(modelId: id).id(id)
                    } else {
                        PickAModel()
                    }
                }
                .safeAreaPadding(.bottom, tabBarHeight)
                .foldableClearance()
                .navigationDestination(for: BookRoute.self) { page($0) }
            }
        }
    }

    private func page(_ route: BookRoute) -> some View {
        Group {
            switch route {
            case .model(let id): ModelPageView(modelId: id)
            case .vehicle(let modelId, let number): VehicleView(modelId: modelId, number: number)
            }
        }
        .safeAreaPadding(.bottom, tabBarHeight)
        .foldableClearance()
    }
}

/// Beside the index before a model's picked.
private struct PickAModel: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 30))
                .foregroundStyle(Palette.faint)
            Mono(String(localized: "PICK A MODEL", comment: "BOOK on a wide screen, beside the index before a model is picked"),
                 size: 11, spacing: 0.14, color: Palette.sub)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .taborScreen()
    }
}

private extension View {
    /// A kept-alive tab: on top when it's the current one, otherwise invisible and out of the way.
    /// `.animation(nil, value: on)` keeps a tab switch crisp even if a caller sets `router.tab`
    /// inside `withAnimation`, without suppressing animations inside the tab itself.
    func tabLayer(on: Bool) -> some View {
        opacity(on ? 1 : 0)
            .zIndex(on ? 1 : 0)
            .animation(nil, value: on)
            .allowsHitTesting(on)
            .accessibilityHidden(!on)
            .environment(\.tabActive, on)
    }
}

extension View {
    /// Custom headers replace the system navigation bar everywhere.
    func taborScreen() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Scrolled content runs up under the Dynamic Island; fade it out behind the clock.
            .overlay { StatusBarScrim() }
            .background(Palette.bg.ignoresSafeArea())
            .foregroundStyle(Palette.ink)
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// Solid behind the status bar, fading out just below it.
struct StatusBarScrim: View {
    var body: some View {
        GeometryReader { g in
            let top = g.safeAreaInsets.top, fade: CGFloat = 10
            LinearGradient(stops: [
                .init(color: Palette.bg.opacity(0.96), location: 0),
                .init(color: Palette.bg.opacity(0.85), location: top / (top + fade)),
                .init(color: Palette.bg.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .frame(height: top + fade)
        }
        .ignoresSafeArea(edges: [.top, .horizontal])
        .allowsHitTesting(false)
    }
}

/// Keep the edge-swipe back gesture even though every screen hides the system nav bar.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
