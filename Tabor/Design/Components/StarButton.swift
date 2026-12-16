import SwiftUI

/// Stars a model (#88): its tags in HUNT get a ★, and HUNT's ★ view shows every one of it
/// running. On the model page and HUNT's card, reading the same stored set.
struct StarButton: View {
    let modelId: String
    /// The card's round chip; on the model page's top bar it sits bare, like SORT.
    var chip = true
    /// Floating 36 pt Liquid Glass circle for top bars alongside glass controls.
    var glass = false
    @AppStorage("starredModels") private var starred = StarredModels()

    var body: some View {
        let on = starred.contains(modelId)
        Button {
            on ? Haptics.shared.tick() : Haptics.shared.completed()
            withAnimation(.snappy) { starred.toggle(modelId) }
        } label: {
            if glass {
                icon(on: on, size: 15, weight: .semibold, color: on ? Palette.yellow : Palette.ink)
                    .frame(width: 36, height: 36)
                    .controlGlass(Circle(), interactive: true)
                    .hitArea(top: 4, bottom: 4, sides: 4)
            } else {
                icon(on: on, size: chip ? 12 : 15, weight: .bold, color: on ? Palette.yellow : Palette.sub)
                    .frame(width: 30, height: 30)
                    .background(chip ? Palette.chip : .clear, in: Circle())
                    .hitArea(top: 7, bottom: 7, sides: 7)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Starred" : "Star this model")
        .accessibilityHint("Starred models get a star in HUNT, and a view of their own.")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func icon(on: Bool, size: CGFloat, weight: Font.Weight, color: Color) -> some View {
        Image(systemName: on ? "star.fill" : "star")
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
            .contentTransition(.symbolEffect(.replace))
    }
}
