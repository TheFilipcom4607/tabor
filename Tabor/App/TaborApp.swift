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
        // Opening the book and the fleet doesn't need the main thread, which has the first
        // screen to set up before it asks for either.
        Task.detached(priority: .userInitiated) { _ = TaborStore.container }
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
        if TaborStore.failed {
            BookWontOpen()
        } else if onboarded {
            RootView()
                .transition(.opacity)
        } else {
            UnonboardedGate(hasCatches: { onboarded = true }) { withAnimation(.easeInOut(duration: 0.35)) { onboarded = true } }
                .transition(.opacity)
        }
    }
}

/// The book's file wouldn't open (`TaborStore.failed`). Nothing else of the app comes up: it
/// would show an empty book, on the widgets too, and a catch stuck in now would be gone by
/// the next launch.
private struct BookWontOpen: View {
    var body: some View {
        VStack(spacing: 14) {
            Text("Couldn't open your book")
                .font(TaborFont.grotesk(24, 700))
                .foregroundStyle(Palette.ink)
            Text("Nothing has been deleted. Your phone may be out of storage: free some up, then close TABOR completely and open it again.")
            Text("Don't delete TABOR, or your book goes with it. If this keeps coming back, write to me:")
            Link("tabor@thefilip.com", destination: URL(string: "mailto:tabor@thefilip.com")!)
                .font(TaborFont.grotesk(15, 600))
                .tint(Palette.yellow)
        }
        .font(TaborFont.grotesk(15, 400))
        .foregroundStyle(Palette.sub)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.bg.ignoresSafeArea())
    }
}

/// Only attached while `onboarded` is false, so onboarded launches avoid a root `@Query`
/// that would otherwise re-evaluate `LaunchGate` whenever the book changes.
private struct UnonboardedGate: View {
    let hasCatches: () -> Void
    let finish: () -> Void
    @Query(Self.oneCatch) private var anyCatch: [Sighting]

    private static var oneCatch: FetchDescriptor<Sighting> {
        var d = FetchDescriptor<Sighting>()
        d.fetchLimit = 1
        return d
    }

    var body: some View {
        if !anyCatch.isEmpty {
            // Remembered, or deleting the last catch would bring the onboarding back.
            Palette.bg.ignoresSafeArea().onAppear(perform: hasCatches)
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

    /// Shots from before iOS closed the app are waiting in `ShotFile.left`.
    var shotsLeft = false

    /// Whatever's open over the tabs, out of the way of where a link, a control or a shared photo
    /// leads, which came up behind it. A reveal stays: its catch isn't in the book yet.
    func closeSheets() {
        guard !hasReveal else { return }
        UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.compactMap(\.keyWindow).first?
            .rootViewController?.dismiss(animated: false)
    }

    /// Shots from the Lock Screen camera (#107), once the phone is unlocked.
    func catchLocked() {
        guard lockedFolders.contains(where: { !readingLockedFolders.contains($0) && LockedShot.hasShots(in: $0) }) else { return }
        closeSheets()
        tab = .catchTab
        bookPath.removeAll()
        incomingPhotos += 1
    }

    /// A photo shared to TABOR: catch it on CATCH, like one picked from the library.
    func catchShared() {
        guard !ShareInbox.isEmpty else { return }
        closeSheets()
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
        // Never taller than the room there is: with the keyboard up in a sheet, CATCH with its tip
        // showing doesn't fit, and growing past it had the layout chase a rounding error for ever.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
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
                    guard let back = withAnimation(.snappy, { undo.undo(in: context) }) else { return Haptics.shared.nope() }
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
        .background {
            BookWatch().equatable()
            BookChores(badges: badges).equatable()
        }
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
                // Kept in memory for days, the app never launched afresh to look for new vehicles.
                if wasAway {
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        await FleetUpdater.checkIfDue()
                    }
                }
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
            router.closeSheets()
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
            router.closeSheets()
            router.tab = .hunt
            UserDefaults.standard.set(true, forKey: CatchControlTip.seenKey)
        }
        // Widget taps.
        .onOpenURL { url in
            sent = true
            if url == ShareInbox.url { return router.catchShared() }
            let target = WidgetLink.target(url)
            if target != nil { router.closeSheets() }
            switch target {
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
        // (a share, the Lock Screen camera) or a page a link opened: then it waits for the next launch.
        .task {
            guard WhatsNew.due else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, !router.hasReveal, !router.capturing, !router.finishing,
                  router.supportSheet == nil, !sent else { return }
            WhatsNew.record()
            whatsNew = true
        }
        .sheet(isPresented: $whatsNew) { WhatsNewSheet() }
        // The shots iOS closed the app on, back on their reveal, as they'd be had it stayed open.
        .task {
            guard await ShotFile.anyLeft() else { return }
            router.shotsLeft = true
            router.incomingPhotos += 1
        }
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

/// Has the book read again whenever it changes (`BookState`). A view of its own, with the only
/// whole-book query outside the tabs, so `RootView` holds none: its body runs on every tab
/// switch. It reads no catch itself: that would run this for every field of every one of them.
private struct BookWatch: View, Equatable {
    nonisolated static func == (a: BookWatch, b: BookWatch) -> Bool { true }

    @Query private var sightings: [Sighting]

    var body: some View {
        let _ = sightings.count
        let _ = BookState.shared.bookChanged()
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            // The query says when catches come and go; an edit to one is a save all the same.
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
                BookState.shared.bookChanged()
            }
    }
}

/// What follows from the book changing: stickers kept small, the lists' pictures made ahead,
/// badges, weather, widgets.
private struct BookChores: View, Equatable {
    nonisolated static func == (a: BookChores, b: BookChores) -> Bool { true }

    let badges: BadgeTracker
    private let book = BookState.shared
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router

    @State private var widgetRefresh = 0

    var body: some View {
        let keys = book.keys
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            // Stickers from before they were kept as HEIC, or from a restored backup: once the
            // first screen has settled.
            .task {
                try? await Task.sleep(for: .seconds(3))
                guard book.rows.contains(where: { $0.stickerFile?.hasSuffix(".png") == true }) else { return }
                await TaborStore.compactStickers((try? context.fetch(FetchDescriptor<Sighting>())) ?? [], in: context)
            }
            // The lists' small pictures, made ahead of time and out of the way (`ThumbStore`).
            .task(id: keys?.pictures, priority: .utility) {
                guard keys != nil, await settled() else { return }
                let rows = book.rows
                let wanted = await Task.detached(priority: .utility) { PicturesByVehicle(rows).smallCopies }.value
                await ThumbStore.fill(wanted)
            }
            // Badges: celebrate anything newly earned, and fill in weather for the weather ones.
            // A catch saves more than once in its first seconds (pictures, place, weather): let
            // it settle, then work the rules out off the main thread, which animates the book.
            .task(id: keys?.records) {
                let catalog = Fleet.catalog
                guard keys != nil, await settled() else { return }
                let records = book.rows.map(\.record)
                let earned = await Task.detached(priority: .utility) { Achievements.evaluate(records, catalog: catalog) }.value
                guard !Task.isCancelled else { return }
                BookState.shared.storeBadges(earned, for: records)
                if badges.update(earned) { router.badgeEarned() }
                let unweathered = FetchDescriptor<Sighting>(predicate: #Predicate { $0.weatherCode == nil && ($0.latitude != nil || $0.district != nil) })
                await WeatherService.backfill((try? context.fetch(unweathered)) ?? [], context: context)
            }
            // Refresh the Home / Lock Screen widgets whenever what they show could have changed.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                widgetRefresh += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                widgetRefresh += 1
            }
            .task(id: "\(widgetRefresh)|\(keys?.widget ?? "")") {
                guard let keys, await settled() else { return }
                await WidgetBridge.publish(book.rows, key: keys.widget)
                // A tracked vehicle just went into the book: its Live Activity says so and ends.
                TrackService.shared.endCaught(book.rows)
            }
    }

    /// Waits for the book to stop changing; false when it changed again meanwhile (the task
    /// was replaced by a newer one).
    private func settled() async -> Bool {
        (try? await Task.sleep(for: .seconds(2))) != nil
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
