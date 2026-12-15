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

/// Bottom bar: floating Liquid Glass capsule with a sliding selection pill on iOS 26+, or a
/// frosted bar on older systems, with per-tab accents and a bounce on switch.
struct TabBar: View {
    @Binding var selection: AppTab
    /// Tapping the tab you're already on (e.g. BOOK pops back to the index).
    var onReselect: (AppTab) -> Void = { _ in }
    @Namespace private var pill
    /// Bumped when a tab becomes active, so only that icon bounces (not the one left behind).
    @State private var bounces: [AppTab: Int] = [:]
    /// The tab just tapped, lit before the app has switched to it. A tab opened for the first
    /// time takes a moment to build (over a second on an older phone), and with the bar waiting
    /// for that the tap looked ignored, so people tapped again (#115).
    @State private var tapped: AppTab?
    private var lit: AppTab { tapped ?? selection }
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall

    var body: some View {
        Group {
            if #available(iOS 26, *) {
                tabRow(floating: true)
                    .padding(4)
                    .glassEffect(.regular.tint(Palette.bg.opacity(0.35)).interactive(), in: Capsule())
                    .padding(.horizontal, 18)
                    .wideColumn(wide || tall)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .background {
                        LinearGradient(stops: [
                            .init(color: Palette.bg.opacity(0), location: 0),
                            .init(color: Palette.bg.opacity(0.55), location: 0.35),
                            .init(color: Palette.bg.opacity(0.92), location: 0.62),
                            .init(color: Palette.bg.opacity(0.98), location: 0.82),
                            .init(color: Palette.bg.opacity(0.99), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        .padding(.top, -16)
                        .ignoresSafeArea(edges: [.bottom, .horizontal])
                        .allowsHitTesting(false)
                    }
            } else {
                tabRow(floating: false)
                    .padding(.horizontal, 10)
                    // Four tabs a thumb's reach apart, not spread across an opened foldable.
                    .wideColumn(wide || tall)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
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

    private func tabRow(floating: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let on = tab == lit
                Button {
                    guard tab != selection else { return onReselect(tab) }
                    HangLog.mark("tab \(tab.rawValue)")
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { tapped = tab }
                    // The switch itself a frame later, so the bar is drawn lit first.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(10))
                        guard tapped == tab else { return }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { selection = tab }
                    }
                } label: {
                    VStack(spacing: floating ? 3 : 5) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: floating ? 18.5 : 19, weight: .semibold))
                            .foregroundStyle(on ? tab.accent : Palette.sub)
                            .symbolEffect(.bounce.down, value: bounces[tab, default: 0])
                            .frame(height: floating ? 22 : 24)
                        Text(tab.rawValue.capitalized)
                            .font(.system(size: floating ? 10.5 : 11, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? tab.accent : Palette.sub)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, floating ? 7 : 0)
                    .padding(.top, floating ? 0 : 9)
                    .background {
                        if floating, on {
                            Capsule()
                                .fill(Color.white.opacity(0.11))
                                .matchedGeometryEffect(id: "tabPill", in: pill)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue.capitalized)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: lit)
    }
}
