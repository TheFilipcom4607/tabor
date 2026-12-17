import SwiftUI
import UIKit

/// The sticker on another background (#62), or another vehicle as a thank-you for a tip. The
/// sets come from `scripts/make_icon.swift`; each needs its name in the target's
/// ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case black, white, blue, urbino, rotem, konstal, swing, solcity, vectio, holo

    var id: Self { self }

    /// nil is the main icon.
    var iconName: String? {
        switch self {
        case .black: nil
        case .white: "AppIcon-White"
        case .blue: "AppIcon-Blue"
        case .urbino: "AppIcon-Urbino"
        case .rotem: "AppIcon-Rotem"
        case .konstal: "AppIcon-Konstal"
        case .swing: "AppIcon-Swing"
        case .solcity: "AppIcon-Solcity"
        case .vectio: "AppIcon-Vectio"
        case .holo: "AppIcon-Holo"
        }
    }

    var preview: String { "\(iconName ?? "AppIcon")-Preview" }

    var label: LocalizedStringKey {
        switch self {
        case .black: "Black"
        case .white: "White"
        case .blue: "Blue"
        // Model names: the same in every language.
        case .urbino: "Urbino"
        case .rotem: "Rotem"
        case .konstal: "105Na"
        case .swing: "Swing"
        case .solcity: "Solcity"
        case .vectio: "Vectio C"
        case .holo: "Holo"
        }
    }

    /// What unlocks it. Only extra icons, never anything you need.
    enum Unlock { case free, anyTip, biggerTip }
    var unlock: Unlock {
        switch self {
        case .black, .white, .blue: .free
        case .holo: .biggerTip
        default: .anyTip
        }
    }

    @MainActor
    static var current: AppIconChoice {
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.iconName == name } ?? .black
    }
}

/// Settings › App icon: a row of the icons, tap one to switch; the supporters’ rows below.
struct AppIconSection: View {
    @State private var current = AppIconChoice.current
    private let jar = TipJar.shared

    var body: some View {
        Section {
            grid(.free)
            group(.anyTip, String(localized: "FOR SUPPORTERS"), symbol: "heart.fill", color: Palette.yellow)
            group(.biggerTip, String(localized: "FOR BIGGER TIPS"), symbol: "sparkles", color: Palette.foilInk)
        } header: {
            Text("App icon")
        } footer: {
            if !jar.isSupporter {
                Text("Any tip in Support TABOR unlocks the vehicles. Either of the bigger two unlocks the holographic icon too.")
            } else if !jar.isBigSupporter {
                Text("Either of the bigger two tips in Support TABOR unlocks the holographic icon.")
            }
        }
        .animation(.snappy, value: current)
        // A refunded tip takes its icons back with it.
        .task(id: [jar.isSupporter, jar.isBigSupporter]) {
            guard locked(current) else { return }
            select(.black)
        }
    }

    private func locked(_ choice: AppIconChoice) -> Bool {
        switch choice.unlock {
        case .free: false
        case .anyTip: !jar.isSupporter
        case .biggerTip: !jar.isBigSupporter
        }
    }

    private func group(_ unlock: AppIconChoice.Unlock, _ title: String, symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title.sentenceCased)
                    .font(TaborFont.grotesk(12.5, 600))
            }
            .foregroundStyle(color)
            grid(unlock)
        }
    }

    private func grid(_ unlock: AppIconChoice.Unlock) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
            ForEach(AppIconChoice.allCases.filter { $0.unlock == unlock }) { button($0) }
        }
        .padding(.vertical, 6)
    }

    private func select(_ choice: AppIconChoice) {
        withAnimation(.snappy) { current = choice }
        UIApplication.shared.setAlternateIconName(choice.iconName) { error in
            // Refused (it happens while the app is mid-transition): show what's really set.
            if error != nil { Task { @MainActor in withAnimation(.snappy) { current = .current } } }
        }
    }

    private func button(_ choice: AppIconChoice) -> some View {
        let on = current == choice
        let locked = locked(choice)
        let big = choice.unlock == .biggerTip
        return Button {
            guard !on else { return }
            guard !locked else { return Haptics.shared.nope() }
            Haptics.shared.tick()
            select(choice)
        } label: {
            VStack(spacing: 6) {
                Image(choice.preview)
                    .resizable()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                            .strokeBorder(Palette.hairline, lineWidth: 1)
                    }
                    .opacity(locked ? 0.45 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if locked {
                            Image(systemName: big ? "sparkles" : "heart.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(big ? Palette.foilInk : Palette.yellow)
                                .padding(5)
                                .background(Palette.card, in: Circle())
                                .offset(x: 4, y: 4)
                        }
                    }
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(on ? Palette.yellow : .clear, lineWidth: 2)
                    }
                Text(choice.label)
                    .font(.footnote)
                    .foregroundStyle(on ? Palette.ink : Palette.sub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        // Custom ButtonStyle rather than the list default, or a List row fires every button in it on any tap.
        .buttonStyle(RowPressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(!locked ? Text(verbatim: "")
            : big ? Text("Either of the bigger two tips in Support TABOR unlocks the holographic icon.")
            : Text("Any tip in Support TABOR unlocks these."))
    }
}
