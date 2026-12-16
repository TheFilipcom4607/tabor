import SwiftUI

/// A coupled tram's other car, or a vintage trailer's motor car and back: tap one of the
/// likeliest numbers, or type it off the car.
struct PartnerSheet: View {
    let model: VehicleModel
    let number: Int
    let suggestions: [CoupledSet.Suggestion]
    /// Numbers already in the book of the models the other car can be from, for NEW vs SEEN AGAIN.
    let owned: Set<Int>
    @Binding var partner: Int?
    @Environment(\.dismiss) private var dismiss
    private let catalog = Fleet.catalog

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let typed = Int(text)
        let problem = typed.flatMap(problem(with:))

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.isCoupled(number)
                         ? "Older trams run as two cars, each with its own number. Add the other car to your book with this one."
                         : "Vintage trams can pull a trailer, which has a number of its own. Add the other car to your book with this one.")
                        .font(TaborFont.grotesk(14))
                        .foregroundStyle(Palette.sub)
                        .lineSpacing(3)

                    if !suggestions.isEmpty {
                        SectionHeading(String(localized: "COUPLED TO \(String(number))?").sentenceCased)
                            .padding(.top, 22)
                            .padding(.bottom, 8)
                        VStack(spacing: 6) {
                            ForEach(suggestions, id: \.number) { s in
                                Button { pick(s.number) } label: { row(s) }
                                    .buttonStyle(RowPressStyle())
                            }
                        }
                    }

                    SectionHeading((suggestions.isEmpty ? String(localized: "ITS FLEET NUMBER") : String(localized: "OR TYPE IT")).sentenceCased)
                        .padding(.top, 22)
                    TextField("", text: $text, prompt: Text("0000").foregroundStyle(Palette.ghost))
                        .font(TaborFont.mono(52, 700))
                        .keyboardType(.numberPad)
                        .focused($focused)
                        .padding(.vertical, 6)
                        .onChange(of: text) { old, new in
                            let digits = String(new.filter(\.isNumber).prefix(5))
                            if digits != new { text = digits; return }
                            if digits != old { Haptics.shared.detent() }
                        }
                    Rectangle().fill(focused ? Palette.yellow : Palette.track).frame(height: 2)
                        .animation(.easeInOut(duration: 0.2), value: focused)
                    if let typed {
                        Text(problem ?? "+ \(typed) · \(tag(typed))")
                            .font(TaborFont.grotesk(13, 600))
                            .foregroundStyle(problem == nil ? Palette.green : Palette.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }

                    if partner != nil {
                        Button(role: .destructive) {
                            Haptics.shared.tick()
                            partner = nil
                            dismiss()
                        } label: {
                            Label("Remove the second car", systemImage: "minus.circle")
                                .font(TaborFont.grotesk(14, 600))
                                .foregroundStyle(Palette.red)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background(Palette.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.red.opacity(0.3)))
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(RowPressStyle())
                        .padding(.top, 22)
                    }
                }
                .padding(22)
                .fitScrollWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.bg)
            .navigationTitle(String(localized: "Second car"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { typed.map(pick) }
                        .fontWeight(.bold)
                        .disabled(typed == nil || problem != nil)
                }
            }
        }
        .tint(Palette.yellow)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .onAppear {
            text = partner.map(String.init) ?? ""
            if suggestions.isEmpty { focused = true }
        }
    }

    private func row(_ s: CoupledSet.Suggestion) -> some View {
        let on = s.number == partner
        return HStack(spacing: 12) {
            Text(String(s.number))
                .font(TaborFont.mono(22, 700))
                .fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                Text(tag(s.number))
                    .font(TaborFont.grotesk(13, 600))
                    .foregroundStyle(owned.contains(s.number) ? Palette.sub : Palette.green)
                Text(why(s.source))
                    .font(TaborFont.grotesk(12.5))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Image(systemName: on ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 20))
                .foregroundStyle(on ? Palette.yellow : Palette.ghost)
        }
        .foregroundStyle(Palette.ink)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(on ? Palette.yellow.opacity(0.08) : Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Palette.yellow.opacity(0.5) : Palette.hairline))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func pick(_ n: Int) {
        Haptics.shared.detent()
        partner = n
        dismiss()
    }

    private func tag(_ n: Int) -> String {
        (owned.contains(n) ? String(localized: "SEEN AGAIN")
         : String(localized: "NEW", comment: "Reveal tile: a model new to you")).sentenceCased
    }

    private func why(_ source: CoupledSet.Suggestion.Source) -> String {
        let raw = switch source {
        case .fixed: String(localized: "ALWAYS RUNS WITH IT")
        case .usual: String(localized: "USUALLY RUNS WITH IT", comment: "Second-car suggestion: the set tramwar.pl lists it in")
        case .photo: String(localized: "ALSO READ IN YOUR PHOTO")
        case .feed: String(localized: "RUNNING RIGHT HERE NOW")
        case .trailer: String(localized: "VINTAGE TRAILER")
        case .neighbour: String(localized: "ONE NUMBER AWAY")
        }
        return raw.sentenceCased
    }

    /// Why a typed number can't be the other car, or nil if it can.
    private func problem(with n: Int) -> String? {
        if n == number { return String(localized: "THAT'S THE CAR YOU SHOT").sentenceCased }
        if catalog.secondCarModel(n, of: number, model: model) != nil { return nil }
        if model.isTrailer(number) { return String(localized: "NOT A CAR THAT PULLS TRAILERS").sentenceCased }
        if model.pullsTrailers(number) { return String(localized: "NOT A VINTAGE TRAILER").sentenceCased }
        if !model.has(n) { return String(localized: "Not a \(model.name) number") }
        return String(localized: "THAT CAR DOESN'T RUN COUPLED").sentenceCased
    }
}
