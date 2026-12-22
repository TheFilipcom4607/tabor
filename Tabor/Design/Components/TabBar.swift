import SwiftUI

enum AppTab: String, CaseIterable {
    case catchTab = "CATCH"
    case hunt = "HUNT"
    case book = "BOOK"
    case me = "ME"

    var accent: Color {
        switch self {
        case .catchTab: Palette.yellow
        case .hunt: Palette.radar
        case .book: Palette.red
        case .me: Palette.green
        }
    }

    var symbol: String {
        switch self {
        case .catchTab: "viewfinder"
        case .hunt: "dot.radiowaves.left.and.right"
        case .book: "square.grid.3x3.fill"
        case .me: "trophy.fill"
        }
    }
}

/// Bottom bar: floating Liquid Glass capsule on iOS 26+, its selection pill lifting into a
/// glass lens under a sliding finger as in the system tab bar, or a
/// frosted bar on older systems, with per-tab accents and a bounce on switch.
struct TabBar: View {
    @Binding var selection: AppTab
    var opened: Set<AppTab> = []
    var bottomSafeArea: CGFloat = 0
    var keyboardOpen = false
    /// Tapping the tab you're already on (e.g. BOOK pops back to the index).
    var onReselect: (AppTab) -> Void = { _ in }
    /// Bumped when a tab becomes active, so only that icon bounces (not the one left behind).
    @State private var bounces: [AppTab: Int] = [:]
    /// The tab just tapped, lit before the app has switched to it. A tab opened for the first
    /// time takes a moment to build (over a second on an older phone), and with the bar waiting
    /// for that the tap looked ignored, so people tapped again (#115).
    @State private var tapped: AppTab?
    /// Where the finger is along the floating bar while it slides across it, like the system
    /// tab bar: the pill follows it freely and the tab under it lights up; letting go opens it.
    /// Not a `@GestureState`: that resets before `onEnded` has lit the new tab, so for a moment
    /// the old one was lit again and the new one's icon bounced twice.
    @State private var dragX: CGFloat?
    /// Only to notice a cancelled slide, which skips `onEnded`: left set, `dragX` would swallow
    /// every later tap.
    @GestureState private var sliding = false
    /// The glass lens is up: from the start of a slide until it has settled on a tab. Not kept
    /// around at rest, where it would only cost the GPU.
    @State private var lens = false
    @State private var rowSize: CGSize = .zero
    /// A slide just ended: the button under the finger mustn't also take it as a tap.
    @State private var justDragged = false
    private var dragTab: AppTab? { dragX.map(tab(at:)) }
    private var lit: AppTab { dragTab ?? tapped ?? selection }
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall

    var body: some View {
        Group {
            if #available(iOS 26, *) {
                tabRow(floating: true)
                    .padding(4)
                    // Barely tinted: enough to read the labels over HUNT's pins.
                    .glassEffect(.regular.tint(Palette.bg.opacity(0.14)).interactive(), in: Capsule())
                    .padding(.horizontal, 20)
                    .wideColumn(wide || tall)
                    .padding(.top, 2)
                    .padding(.bottom, floatingBottomPadding)
                    .background {
                        LinearGradient(stops: [
                            .init(color: Palette.bg.opacity(0), location: 0),
                            .init(color: Palette.bg.opacity(0.18), location: 0.38),
                            .init(color: Palette.bg.opacity(0.45), location: 0.68),
                            .init(color: Palette.bg.opacity(0.75), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        .padding(.top, -12)
                        .ignoresSafeArea(edges: [.bottom, .horizontal])
                        .allowsHitTesting(false)
                    }
            } else {
                tabRow(floating: false)
                    .padding(.horizontal, 10)
                    // Four tabs a thumb's reach apart, not spread across an opened foldable.
                    .wideColumn(wide || tall)
                    .padding(.top, 4)
                    .padding(.bottom, bottomSafeArea == 0 ? 8 : 2)
                    // Frosted, so whatever scrolls underneath still reads as being there.
                    .background {
                        Rectangle().fill(.ultraThinMaterial)
                            .overlay(Palette.bg.opacity(0.72))
                            .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                            .ignoresSafeArea(edges: [.bottom, .horizontal])
                    }
            }
        }
        // Also when the app switches tabs itself (a catch jumping to the book).
        .onChange(of: lit) { _, new in bounces[new, default: 0] += 1 }
        .onChange(of: selection) { tapped = nil }
    }

    private var floatingBottomPadding: CGFloat {
        if keyboardOpen { return 4 }
        if bottomSafeArea < 10 { return 10 - bottomSafeArea }
        return -(max(0, bottomSafeArea - 20))
    }

    private func tabRow(floating: Bool) -> some View {
        // Clearer glass needs lighter labels.
        let idle = floating ? Palette.ink.opacity(0.78) : Palette.sub
        return HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let on = tab == lit
                let moat = floating ? EdgeInsets(
                    top: 4,
                    leading: tab == .catchTab ? 4 : 0,
                    bottom: 4,
                    trailing: tab == .me ? 4 : 0
                ) : EdgeInsets()
                Button {
                    guard dragX == nil, !justDragged else { return }
                    guard tab != selection else { return onReselect(tab) }
                    open(tab)
                } label: {
                    VStack(spacing: floating ? 3 : 5) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: floating ? 18.5 : 19, weight: .semibold))
                            .foregroundStyle(on ? tab.accent : idle)
                            .symbolEffect(.bounce.down, value: bounces[tab, default: 0])
                            .frame(height: floating ? 22 : 24)
                        Text(tab.rawValue.capitalized)
                            .font(.system(size: floating ? 10.5 : 11, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? tab.accent : idle)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, floating ? 7 : 6)
                    .background {
                        if !floating {
                            Capsule()
                                .fill(on ? tab.accent.opacity(0.14) : .clear)
                                .padding(.horizontal, 2)
                        }
                    }
                    .padding(.top, floating ? 0 : 2)
                    .padding(moat)
                    .contentShape(Rectangle())
                    .padding(EdgeInsets(top: -moat.top, leading: -moat.leading, bottom: -moat.bottom, trailing: -moat.trailing))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue.capitalized)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            if floating, rowSize.width > 0 {
                Capsule()
                    .fill(Color.white.opacity(lens ? 0 : 0.13))
                    .frame(width: pillSize.width, height: pillSize.height)
                    .offset(x: pillX)
                    .allowsHitTesting(false)
                // Behind the icons: over them it bent the name you're picking out of shape.
                if #available(iOS 26, *), lens { lensPill }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { rowSize = $0 }
        // High priority: a slide past a few points takes the touch from the buttons; a tap
        // never gets that far, fails it, and goes to the button as before.
        .highPriorityGesture(floating ? slide : nil)
        .onChange(of: sliding) { _, on in
            guard !on else { return }
            // After onEnded, which has already put it down unless the slide was cancelled.
            Task { @MainActor in
                if !sliding, dragX != nil { putDown() }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: lit)
    }

    private var pillSize: CGSize {
        CGSize(width: max(rowSize.width / CGFloat(AppTab.allCases.count) - 4, 0), height: max(rowSize.height - 8, 0))
    }

    /// The pill's left edge in the row: under the finger, or centred on the lit tab.
    private var pillX: CGFloat {
        let cell = rowSize.width / CGFloat(AppTab.allCases.count)
        let middle = dragX ?? cell * (CGFloat(AppTab.allCases.firstIndex(of: lit) ?? 0) + 0.5)
        return min(max(middle - pillSize.width / 2, 4), rowSize.width - pillSize.width - 4)
    }

    /// Lifted off the bar while the finger is down, a little bigger than the pill at rest.
    @available(iOS 26, *)
    private var lensPill: some View {
        let up = dragX != nil
        return Color.clear
            .frame(width: pillSize.width + (up ? 14 : 0), height: pillSize.height + (up ? 16 : 0))
            .glassEffect(.clear, in: Capsule())
            .offset(x: pillX - (up ? 7 : 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
    }

    /// Lets the pill go: it springs onto the lit tab and the lens melts back into the bar.
    private func putDown(on tab: AppTab? = nil) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            tapped = tab
            dragX = nil
        } completion: {
            guard dragX == nil else { return }
            withAnimation(.easeOut(duration: 0.15)) { lens = false }
        }
    }

    private func tab(at x: CGFloat) -> AppTab {
        let all = AppTab.allCases
        let i = Int(x / max(rowSize.width, 1) * CGFloat(all.count))
        return all[min(max(i, 0), all.count - 1)]
    }

    /// Sliding a finger along the bar: starts past a few points, so a tap stays a tap.
    private var slide: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .updating($sliding) { _, on, _ in on = true }
            .onChanged { g in
                if dragTab != tab(at: g.location.x) { Haptics.shared.tick() }
                withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.86)) {
                    lens = true
                    dragX = g.location.x
                }
            }
            .onEnded { g in
                let tab = tab(at: g.location.x)
                justDragged = true
                putDown(on: tab)
                if tab != selection { open(tab) } else { tapped = nil }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    justDragged = false
                }
            }
    }

    private func open(_ tab: AppTab) {
        let first = !opened.contains(tab)
        HangLog.mark("tab \(selection.rawValue)→\(tab.rawValue)")
        TabTiming.begin(from: selection, to: tab, first: first)
        if first {
            if tab == .hunt { RoutesUpdater.shared.readCache() }
            // A tab opened for the first time still takes a moment to build: light the
            // pill on this frame, then switch un-animated so the full-screen tabs don't
            // crossfade or delay camera teardown.
            tapped = tab
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(10))
                guard tapped == tab else { return }
                TabTiming.switched()
                selection = tab
            }
        } else {
            // Already built: switch straight away without crossfading the pages; the
            // pill still glides through `.animation(..., value: lit)` on `tabRow`.
            TabTiming.switched()
            selection = tab
        }
    }
}
