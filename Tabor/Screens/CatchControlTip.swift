import SwiftUI

/// The Lock Screen / Control Center / Action button control is the fastest way to a passing
/// bus, but nothing in the system advertises it. CATCH mentions it once, after a few catches,
/// when you know the app and have likely fumbled with Face ID while a bus pulled away.
enum CatchControlTip {
    static let seenKey = "catchControlTipSeen"
    static let afterCatches = 3
}

/// Sits in CATCH's read-chip slot while nothing is read, so it never covers the brackets.
struct CatchControlTipCard: View {
    var open: () -> Void
    var dismiss: () -> Void

    var body: some View {
        TipCard(icon: "lock.fill", kicker: "BUSES DON'T WAIT", title: "Catch straight from the Lock Screen",
                glass: true, open: open, dismiss: dismiss)
    }
}

/// How to put the catch control where a thumb can reach it without unlocking.
struct CatchControlHowTo: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Mono("CATCH FASTER", size: 10.5, weight: 600, spacing: 0.14, color: Palette.yellow)
                        ScreenTitle(text: String(localized: "One tap, camera on"), size: 27)
                        Text("TABOR has a Catch button for your Lock Screen, Control Center and Action button. It opens straight to the camera, even from a locked phone. There's a Hunt button too, for the live map.")
                            .font(TaborFont.grotesk(14))
                            .foregroundStyle(Palette.sub)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HowToSteps(icon: "lock.fill", title: String(localized: "Lock Screen"), steps: [
                        String(localized: "Touch and hold the Lock Screen, then tap Customize."),
                        String(localized: "Tap one of the buttons at the bottom, or − to clear one first."),
                        String(localized: "Search for TABOR and pick Catch a vehicle."),
                    ])
                    HowToSteps(icon: "switch.2", title: String(localized: "Control Center"), steps: [
                        String(localized: "Swipe down from the top-right corner."),
                        String(localized: "Tap + at the top left, then Add a Control."),
                        String(localized: "Search for TABOR and pick Catch a vehicle."),
                    ])
                    HowToSteps(icon: "button.horizontal.top.press", title: String(localized: "Action button"), steps: [
                        String(localized: "On iPhones that have one: Settings › Action Button."),
                        String(localized: "Swipe to Controls, then choose Catch a vehicle."),
                    ])
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .fitScrollWidth()
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Palette.yellow)
        .foregroundStyle(Palette.ink)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .environment(\.colorScheme, .dark)
    }
}

/// A card of numbered steps under an icon and a title, for the how-to sheets.
struct HowToSteps: View {
    let icon: String
    let title: String
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.yellow)
                    .frame(width: 22)
                Text(title).font(TaborFont.grotesk(16, 650))
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Mono("\(i + 1)", size: 11, weight: 700, spacing: 0, color: Palette.yellow)
                        .frame(width: 22, height: 22)
                        .background(Palette.yellow.opacity(0.14), in: Circle())
                    Text(step)
                        .font(TaborFont.grotesk(14))
                        .foregroundStyle(Palette.routeInk)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }
}
