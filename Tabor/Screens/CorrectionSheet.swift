import SwiftData
import SwiftUI

/// Fix the number, pick the model (database matches first) and note the line.
struct CorrectionSheet: View {
    @Binding var draft: CatchDraft
    var title = String(localized: "Fix the catch")
    @Query private var manual: [ManualAssignment]
    @Environment(\.dismiss) private var dismiss

    @State private var numberText = ""
    /// Typing a works car's code (S-9) instead of a number.
    @State private var codeMode = false
    @State private var line = ""
    @State private var modelId: String?
    @State private var pickedByHand = false
    @State private var search = ""
    @State private var kind: VehicleKind?
    /// The line a RUNNING NEARBY chip filled in, so another chip may replace it.
    @State private var lineFromChip: String?
    /// The kind the typed line set, so a different line may change it (a kind you tap stays).
    @State private var kindFromLine: VehicleKind?
    /// In the event wrap the reveal found or offered: the way to take a wrong one off.
    @State private var wrapOn = false
    @FocusState private var numberFocused: Bool
    @FocusState private var lineFocused: Bool

    private let catalog = Fleet.catalog
    private let live = LiveFleetService.shared
    private let routes = RoutesUpdater.shared

    var body: some View {
        let number = typedNumber
        let match = number.map { catalog.match(number: $0, kind: kind, manual: manual.map) } ?? .unknown
        let candidates = match.candidates
        let onLine = self.onLine
        let searched = { (m: VehicleModel) in
            search.isEmpty || m.name.localizedStandardContains(search) || (m.code ?? "").localizedStandardContains(search)
        }
        let lineModels = onLine.models.filter { m in !candidates.contains { $0.id == m.id } && searched(m) }
        let lineIds = Set(lineModels.map(\.id))
        let others = catalog.pickerOrder(candidates: candidates, kind: kind)
            .dropFirst(candidates.count)
            .filter { !lineIds.contains($0.id) && searched($0) }
        // As the feed writes it ("L-8"), whatever case and dashes went into the field.
        let lineName = onLine.running.first?.vehicle.line ?? line.trimmingCharacters(in: .whitespaces).uppercased()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeading("Fleet number")
                    TextField("", text: $numberText, prompt: Text(verbatim: codeMode ? "S-9" : "0000").foregroundStyle(Palette.ghost))
                        .font(TaborFont.mono(52, 700))
                        .keyboardType(codeMode ? .asciiCapable : .numberPad)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($numberFocused)
                        // A focused field keeps its keyboard: a new field brings the other one.
                        .id(codeMode)
                        .padding(.vertical, 6)
                        .onChange(of: numberText) { old, new in
                            // Case is left as typed: rewriting it races fast typing, and codes match any case.
                            let kept = codeMode ? String(new.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(5))
                                : String(new.filter(\.isNumber).prefix(5))
                            if kept != new { numberText = kept; return }
                            if kept != old { Haptics.shared.detent() }
                            autoPick()
                        }
                    Rectangle().fill(numberFocused ? Palette.yellow : Palette.track).frame(height: 2)
                        .animation(.easeInOut(duration: 0.2), value: numberFocused)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Mono(status(match, number: number), size: 10.5, color: statusColor(match, number: number))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            toggleCodeButton
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Mono(status(match, number: number), size: 10.5, color: statusColor(match, number: number))
                                .fixedSize(horizontal: false, vertical: true)
                            toggleCodeButton
                        }
                    }
                    .padding(.top, 8)

                    // Said once it's asked for, not up front: a box saying it took half the sheet (#73).
                    if codeMode {
                        Text("A few works trams carry a code like S-9 instead of a number.")
                            .font(TaborFont.grotesk(12.5))
                            .foregroundStyle(Palette.sub)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }

                    // Missed the number? What was running right there when you shot (#41).
                    let running = nearbyChoices
                    if !running.isEmpty {
                        SectionHeading(String(localized: "RUNNING NEARBY").sentenceCased)
                            .padding(.top, 18)
                            .padding(.bottom, 8)
                        ScrollView(.horizontal) {
                            HStack(spacing: 7) {
                                ForEach(running, id: \.self) { n in
                                    vehicleChip(n.vehicle, detail: "\(n.vehicle.line) · \(distanceText(n.distance))",
                                                on: n.vehicle.number == number)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                    }

                    // Polish chips are wider and used to squeeze LINE's label out, leaving a
                    // bare "—" circle nobody could place (#48); then it goes on a row of its own.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) {
                            kindChips
                            Spacer(minLength: 0)
                            lineField
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 7) { kindChips }
                            lineField
                        }
                    }
                    .padding(.top, 18)

                    // A typed line used to change nothing on screen (#50): now it lists what runs it.
                    if !onLine.running.isEmpty {
                        SectionHeading("On line \(lineName) now")
                            .padding(.top, 18)
                            .padding(.bottom, 8)
                        ScrollView(.horizontal) {
                            HStack(spacing: 7) {
                                ForEach(onLine.running.prefix(10), id: \.self) { r in
                                    vehicleChip(r.vehicle, detail: r.distance.map(distanceText) ?? "", on: r.vehicle.number == number)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                    } else if !lineName.isEmpty {
                        Mono(lineFeedAsked ? String(localized: "LINE \(lineName) ISN'T RUNNING NOW · SAVED WITH THE CATCH")
                                           : String(localized: "THE LINE IS SAVED WITH THE CATCH"),
                             size: 10, color: Palette.dim)
                            .padding(.top, 10)
                    }

                    // Only for the vehicle the reveal checked: another number gets checked afresh.
                    if let finding = draft.wrapFinding, number == draft.number {
                        SectionHeading("Event wrap")
                            .padding(.top, 22)
                            .padding(.bottom, 8)
                        Toggle(isOn: $wrapOn) {
                            HStack(spacing: 10) {
                                WrapTag(wrap: finding.wrap, size: 11)
                                Text(wrapOn ? "Caught in it" : "Not in it")
                                    .font(TaborFont.grotesk(14))
                                    .foregroundStyle(Palette.sub)
                            }
                        }
                        .tint(Palette.foilInk)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.hairline))
                        .onChange(of: wrapOn) { Haptics.shared.detent() }
                    }

                    if !candidates.isEmpty {
                        SectionHeading(candidates.count > 1 ? String(localized: "THIS NUMBER EXISTS ON").sentenceCased : String(localized: "In the ZTM database"))
                            .padding(.top, 22)
                            .padding(.bottom, 8)
                        VStack(spacing: 6) {
                            ForEach(candidates) { m in modelRow(m, number: number) }
                        }
                    }

                    if !lineModels.isEmpty {
                        SectionHeading("Models on line \(lineName)")
                            .padding(.top, 22)
                            .padding(.bottom, 8)
                        VStack(spacing: 6) {
                            ForEach(lineModels) { m in modelRow(m, number: number) }
                        }
                    }

                    SectionHeading((candidates.isEmpty ? String(localized: "PICK THE MODEL") : String(localized: "SOMETHING ELSE")).sentenceCased)
                        .padding(.top, 22)
                        .padding(.bottom, 8)
                    // Under four digits it's most likely still being typed.
                    if let number, number >= 1000, !catalog.isKnown(number: number) {
                        reportLink(number)
                            .padding(.bottom, 12)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.faint)
                        TextField("", text: $search, prompt: Text("Search models").foregroundStyle(Palette.faint))
                            .font(TaborFont.grotesk(15))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                        if !search.isEmpty {
                            Button {
                                search = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Palette.faint)
                                    .hitArea(top: 8, bottom: 8, sides: 8)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear the search")
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.hairline))
                    .padding(.bottom, 8)
                    LazyVStack(spacing: 6) {
                        ForEach(Array(others)) { m in modelRow(m, number: number) }
                    }
                }
                .padding(22)
                .fitScrollWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.bg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let sameVehicle = number == draft.number
                        draft.number = number
                        draft.modelId = modelId
                        draft.line = line.nonEmpty
                        // Decided here rather than when the row was tapped: the number may have
                        // changed since, leaving a model picked for another number that ZTM
                        // doesn't list under this one.
                        let listed = number.flatMap { n in modelId.flatMap(catalog.model(id:)).map { $0.numbers.contains(n) } }
                        // A pick saved for this number before wins over the database until it's
                        // corrected, so choosing another model has to reach it.
                        let saved = number.flatMap { manual.map[$0] }
                        draft.modelPickedByHand = pickedByHand || listed == false || (saved != nil && saved != modelId)
                        if let finding = draft.wrapFinding, sameVehicle, wrapOn != (draft.wrap != nil) {
                            draft.wrap = wrapOn ? finding.wrap : nil
                            draft.debug?.log(wrapOn ? "wrap-confirmed" : "wrap-off", number: number, modelId: modelId, note: finding.wrap.id)
                        }
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(number == nil || modelId == nil)
                }
            }
        }
        .tint(Palette.yellow)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .onAppear {
            codeMode = draft.number.map(FleetNumber.isCoded) ?? false
            numberText = draft.number.map(FleetNumber.label) ?? ""
            line = draft.line ?? ""
            modelId = draft.modelId
            pickedByHand = draft.modelPickedByHand
            wrapOn = draft.wrap != nil
            if draft.number == nil { numberFocused = true }
            routes.prepare()
        }
        .onChange(of: onLine.kind) { applyLineKind() }
    }

    /// The live vehicles around you at the shutter, nearest first: camera shots only.
    private var nearbyChoices: [NearbyVehicle] {
        var seen = Set<String>()
        return draft.nearby
            .filter { seen.insert("\($0.vehicle.kind.rawValue)#\($0.vehicle.number)").inserted }
            .prefix(6)
            .map { $0 }
    }

    /// The live feed is only asked about a photo from the last half hour: it says what's out now,
    /// not what was out when an older shot was taken.
    private var lineFeedAsked: Bool {
        Date().timeIntervalSince(draft.date) < 30 * 60 && live.fresh(maxAge: 120) != nil
    }

    private var onLine: LineLookup.Result {
        let here = LocationService.shared.recent(maxAge: 300).map { (lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        return LineLookup.lookup(line, snapshot: lineFeedAsked ? live.fresh(maxAge: 120) : nil, routes: routes.book,
                                 near: here, catalog: catalog, manual: manual.map)
    }

    /// The line says bus or tram, unless you tapped a kind yourself.
    private func applyLineKind() {
        guard kind == nil || kind == kindFromLine, onLine.kind != kind else { return }
        kind = onLine.kind
        kindFromLine = kind
        // Never over a model you picked by hand.
        if !pickedByHand { autoPick() }
    }

    private func distanceText(_ metres: Double) -> String {
        metres < 1000 ? "\(Int((metres / 10).rounded()) * 10) m"
            : "\((metres / 1000).formatted(.number.precision(.fractionLength(1)))) km"
    }

    private var toggleCodeButton: some View {
        // A few works cars have a code painted on instead of a number. Nothing read
        // is all the camera gets off one, so then it asks in the works colour.
        let accent = offersCode && !codeMode ? Tier.works.color : Palette.yellow
        let label = codeMode ? String(localized: "A NUMBER").sentenceCased
            : offersCode ? String(localized: "A WORKS TRAM?").sentenceCased : String(localized: "A code, like S-9?")
        return Button(action: toggleCode) {
            Text(label)
                .font(TaborFont.grotesk(12.5, 600))
                .foregroundStyle(accent)
                .lineLimit(1)
                .fixedSize()
                .padding(.vertical, 6)
                .padding(.horizontal, 11)
                .background(accent.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(accent.opacity(0.35)))
                .hitArea(top: 8, bottom: 8, sides: 4)
        }
        .buttonStyle(RowPressStyle())
    }

    private func vehicleChip(_ v: LiveVehicle, detail: String, on: Bool) -> some View {
        Button {
            Haptics.shared.tick()
            // Picked: the keyboard would only hide the model it just matched.
            lineFocused = false
            numberFocused = false
            // Always a number, even when a code was being typed.
            codeMode = false
            numberText = String(v.number)
            kind = v.kind
            // The line comes along unless you typed one yourself.
            if line.isEmpty || line == draft.autoLine || line == lineFromChip {
                line = v.line
                lineFromChip = v.line
            }
            autoPick()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: v.kind == .bus ? "bus.fill" : "tram.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(String(v.number))
                    .font(TaborFont.mono(14, 700))
                if !detail.isEmpty {
                    Mono(detail, size: 10, color: on ? Palette.bg.opacity(0.7) : Palette.dim)
                }
            }
            .foregroundStyle(on ? Palette.bg : Palette.ink)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(on ? Palette.yellow : Palette.card, in: Capsule())
            .overlay(Capsule().stroke(on ? .clear : Palette.hairline))
        }
        .buttonStyle(RowPressStyle())
    }

    @ViewBuilder private var kindChips: some View {
        kindChip(nil, String(localized: "ANY", comment: "Vehicle kind: bus or tram").sentenceCased)
        kindChip(.bus, VehicleKind.bus.name.sentenceCased)
        kindChip(.tram, VehicleKind.tram.name.sentenceCased)
    }

    private var lineField: some View {
        HStack(spacing: 6) {
            Text("Line")
                .font(TaborFont.grotesk(13, 600))
                .foregroundStyle(Palette.sub)
                .fixedSize()
            TextField("", text: $line, prompt: Text("—").foregroundStyle(Palette.ghost))
                .font(TaborFont.mono(15, 700))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .submitLabel(.done)
                .focused($lineFocused)
                .frame(width: 54)
        }
        .frame(height: 34)
        .padding(.horizontal, 12)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().stroke(lineFocused ? Palette.yellow.opacity(0.6) : Palette.hairline))
        .animation(.easeInOut(duration: 0.2), value: lineFocused)
        .fixedSize()
    }

    private func kindChip(_ k: VehicleKind?, _ label: String) -> some View {
        let on = kind == k
        return Button {
            Haptics.shared.tick()
            kind = k
            kindFromLine = nil
            autoPick()
        } label: {
            Text(label)
                .font(TaborFont.grotesk(13, 600))
                .foregroundStyle(on ? Palette.bg : Palette.sub)
                .lineLimit(1)
                .frame(height: 34)
                .padding(.horizontal, 12)
                .background(on ? Palette.ink : Palette.card, in: Capsule())
                .overlay(Capsule().stroke(on ? .clear : Palette.hairline))
        }
        .buttonStyle(RowPressStyle())
    }

    @ViewBuilder private func modelRow(_ m: VehicleModel, number: Int?) -> some View {
        let on = m.id == modelId
        let inDatabase = number.map { m.numbers.contains($0) } ?? false
        Button {
            Haptics.shared.detent()
            modelId = m.id
            // Only remember it as a manual override when it disagrees with ZTM.
            pickedByHand = !inDatabase
        } label: {
            HStack(spacing: 10) {
                KindTag(kind: m.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name)
                        .font(TaborFont.grotesk(15, 600))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Mono([m.operators.first?.uppercased(), m.yearsDisplay, String(localized: "\(m.progressFleet) EXIST")]
                        .compactMap { $0 }.joined(separator: " · "), size: 9.5)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(on ? Palette.yellow : Palette.ghost)
                    .contentTransition(.symbolEffect(.replace))
            }
            .foregroundStyle(Palette.ink)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(on ? Palette.yellow.opacity(0.08) : Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Palette.yellow.opacity(0.5) : Palette.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(RowPressStyle())
        // Under the row, so nothing above your finger moves.
        if on, !inDatabase, let number, catalog.isKnown(number: number) {
            reportLink(number)
                .padding(.vertical, 6)
        }
    }

    /// The vehicle form on GitHub with the number filled in: for one the database lacks, or has
    /// under another model than the one you picked.
    private func reportLink(_ number: Int) -> some View {
        let form = URL(string: "https://github.com/TheFilipcom4607/tabor/issues/new?template=3-vehicle.yml")!
        return Link(destination: form.appending(queryItems: [URLQueryItem(name: "numbers", value: FleetNumber.label(number))])) {
            (Text("Vehicle missing, or its model wrong?").foregroundStyle(Palette.sub)
                + Text(verbatim: " ")
                + Text("Report it on GitHub and I'll check.").foregroundStyle(Palette.yellow))
                .font(TaborFont.grotesk(12.5))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hitArea(top: 6, bottom: 6, sides: 0)
        }
    }

    /// Nothing was read, which is all the camera gets off a works car with a code painted on
    /// instead of a number (S-9, P1). They're all trams, so not in BUS mode.
    private var offersCode: Bool { draft.number == nil && draft.mode != .bus }

    private func toggleCode() {
        Haptics.shared.tick()
        codeMode.toggle()
        numberText = ""
        Task { numberFocused = true }
    }

    /// The number typed, or the one a typed works car's code is kept under.
    private var typedNumber: Int? {
        codeMode ? catalog.vehicle(code: numberText)?.number : Int(numberText)
    }

    /// When the number maps to exactly one model, select it for the user. When it doesn't, the
    /// model left from the number before goes, unless you picked it: Done would have saved it
    /// as your own pick for this one, for every later catch.
    private func autoPick() {
        guard let n = typedNumber else { return }
        if case .certain(let m) = catalog.match(number: n, kind: kind, manual: manual.map) {
            if modelId != m.id { Haptics.shared.numberLocked(isNew: false) }
            modelId = m.id
            pickedByHand = false
        } else if !pickedByHand, modelId.flatMap(catalog.model(id:))?.has(n) != true {
            modelId = n == draft.number ? draft.modelId : nil
        }
    }

    private func status(_ match: ModelMatch, number: Int?) -> String {
        if codeMode, number == nil {
            return numberText.isEmpty ? String(localized: "THE CODE ON THE CAR") : String(localized: "NO WORKS CAR HAS THIS CODE")
        }
        guard number != nil else { return String(localized: "READ IT OFF THE FRONT, SIDE OR BACK") }
        switch match {
        case .certain(let m): return String(localized: "MATCH · \(m.name.uppercased())")
        case .ambiguous(let ms): return String(localized: "\(ms.count) VEHICLES HAVE THIS NUMBER — PICK ONE")
        case .unknown: return String(localized: "NOT IN THE ZTM DATABASE — PICK THE MODEL YOURSELF")
        }
    }

    private func statusColor(_ match: ModelMatch, number: Int?) -> Color {
        guard number != nil else { return Palette.dim }
        switch match {
        case .certain: return Palette.green
        case .ambiguous: return Palette.yellow
        case .unknown: return Palette.dim
        }
    }
}
