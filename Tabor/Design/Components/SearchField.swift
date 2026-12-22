import SwiftUI

/// The search field in the catch log and BOOK: a glass pill with a clear button.
struct SearchField: View {
    @Binding var query: String
    let prompt: LocalizedStringKey
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.sub)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text(prompt).foregroundStyle(Palette.sub))
                .font(TaborFont.grotesk(15, 500))
                .foregroundStyle(Palette.ink)
                .tint(Palette.yellow)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused(focused)
                .accessibilityLabel("Search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.sub)
                        .hitArea(top: 10, bottom: 10, sides: 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .controlGlass(Capsule(), interactive: true)
        // The whole pill, not only the line of text in it.
        .contentShape(Capsule())
        .onTapGesture { focused.wrappedValue = true }
    }
}

/// Nothing fits what was typed: says so, and what can be searched for.
struct NothingFound: View {
    let query: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Palette.dim)
                .accessibilityHidden(true)
            Text("Nothing fits “\(query.trimmingCharacters(in: .whitespaces))”")
                .font(TaborFont.grotesk(18, 650))
                .foregroundStyle(Palette.ink)
            Text("Try a number, model, street, district, line, date or livery. More words narrow it down.")
                .font(TaborFont.grotesk(13.5))
                .foregroundStyle(Palette.sub)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 22)
    }
}
