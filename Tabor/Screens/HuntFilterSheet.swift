import SwiftUI

/// Pick what HUNT shows: buses or trams only, whole rarities or particular models, any of
/// which counts (a wanted list), and specs that narrow it down (length, drive, floor). Changes
/// apply as you tap, so the map behind the half-height sheet follows.
struct HuntFilterSheet: View {
    @Environment(\.dynamicTypeSize) private var type
    @Binding var targets: HuntTargets
    /// Every uncaught vehicle running right now, anywhere (in the ALL view, caught ones too).
    let running: [WantedPin]
    /// `running` includes vehicles you've caught.
    let withCaught: Bool
    /// Whether distances in `running` are from you; without a fix they're from the map's
    /// centre, which says nothing about how far you'd have to go, so they aren't shown.
    let hasFix: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    /// Fixed when the sheet opens, so rows don't jump about as the feed refreshes or as you tick them.
    @State private var order: [String]
    @AppStorage("savedHunts") private var saved = SavedHunts()
    /// The filter being named, for saving or renaming.
    @State private var naming: HuntTargets?
    @State private var name = ""
    private let catalog = Fleet.catalog

    init(targets: Binding<HuntTargets>, running: [WantedPin], withCaught: Bool, hasFix: Bool) {
        _targets = targets
        self.running = running
        self.withCaught = withCaught
        self.hasFix = hasFix
        _order = State(initialValue: Self.initialOrder(Fleet.catalog.models, running: running, picked: targets.wrappedValue.models))
    }

    var body: some View {
        // Read once: the binding decodes the stored filter on every read.
        let picked = targets
        let byKind = Dictionary(grouping: running, by: \.model.kind)
        // Rarity counts follow the type picked, so they say what you'd actually get.
        let ofKind = picked.kind.map { byKind[$0] ?? [] } ?? running
        let byModel = Dictionary(grouping: running, by: \.model.id)
        let byTier = Dictionary(grouping: ofKind, by: \.model.tier)
        let models = shownModels(kind: picked.kind)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    savedRow(picked: picked)

                    SectionHeading("Type") {
                        trailingNote((withCaught ? String(localized: "OUT NOW") : String(localized: "UNCAUGHT, OUT NOW")).sentenceCased)
                    }
                    .padding(.bottom, 8)
                    let kinds = type.isHuge ? AnyLayout(FlowRow(spacing: 7)) : AnyLayout(HStackLayout(spacing: 7))
                    kinds {
                        ForEach(VehicleKind.allCases, id: \.self) { k in
                            kindChip(k, count: byKind[k]?.count ?? 0, on: picked.kind == k)
                        }
                    }

                    SectionHeading("Rarity")
                        .padding(.top, 20)
                        .padding(.bottom, 8)
                    FlowRow(spacing: 7) {
                        // Works cars aren't on the live feed, so HUNT never has one to show.
                        ForEach(Tier.allCases.filter { $0 != .works }, id: \.self) { t in
                            tierChip(t, count: byTier[t]?.count ?? 0, on: picked.tiers.contains(t))
                        }
                    }

                    specs(picked: picked, running: ofKind)

                    SectionHeading("Models")
                        .padding(.top, 20)
                        .padding(.bottom, 8)
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(TaborFont.system(13, 600))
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
                                    .font(TaborFont.system(15, 400))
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
                        ForEach(models) { m in modelRow(m, out: byModel[m.id] ?? [], on: picked.models.contains(m.id)) }
                    }
                    if models.isEmpty {
                        Text("No model matches “\(search)”")
                            .font(TaborFont.grotesk(13.5))
                            .foregroundStyle(Palette.sub)
                            .padding(.top, 10)
                    }
                }
                .padding(22)
                .fitScrollWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.bg)
            .navigationTitle("Filter the hunt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        Haptics.shared.tick()
                        withAnimation(.snappy) { targets = HuntTargets() }
                    }
                    .disabled(picked.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
        }
        .tint(Palette.radar)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .alert(String(localized: "Name this filter"), isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField(String(localized: "Name"), text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let naming else { return }
                if saved.save(naming, name: String(name.prefix(40))) { Haptics.shared.completed() }
            }
        }
    }

    // MARK: - Pieces

    /// Filters you've kept (#89), one tap to put back, and a chip to keep the one you have now.
    /// The row and its SAVE chip are always there, the chip only dimmed when there's nothing new
    /// to save, so ticking a model doesn't shove the list down under your finger (#93).
    private func savedRow(picked: HuntTargets) -> some View {
        let unsaved = !picked.isEmpty && saved.saved(picked) == nil
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeading(String(localized: "SAVED").sentenceCased) {
                if unsaved, saved.isFull {
                    trailingNote(String(localized: "DELETE ONE TO SAVE ANOTHER").sentenceCased)
                } else if !saved.list.isEmpty {
                    trailingNote(String(localized: "HOLD TO RENAME").sentenceCased)
                }
            }
            .padding(.bottom, 8)
            FlowRow(spacing: 7) {
                ForEach(saved.list) { s in savedChip(s, on: s.targets == picked) }
                if !saved.isFull {
                    Button {
                        Haptics.shared.tick()
                        name = picked.summary(catalog: catalog)
                        naming = picked
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(TaborFont.system(11, 700))
                            Text(String(localized: "SAVE THIS FILTER").sentenceCased)
                                .font(TaborFont.grotesk(13, 600))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Palette.radar)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 12)
                        .overlay(Capsule().stroke(Palette.radar.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .opacity(unsaved ? 1 : 0.35)
                    }
                    .buttonStyle(RowPressStyle())
                    .disabled(!unsaved)
                }
            }
            .padding(.bottom, 20)
        }
    }

    /// Tapping the lit one clears the filter, like the type chips go back to both.
    private func savedChip(_ s: SavedHunt, on: Bool) -> some View {
        let count = running.filter(s.targets.matches).count
        return Button {
            Haptics.shared.tick()
            withAnimation(.snappy) { targets = on ? HuntTargets() : s.targets }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill").font(TaborFont.system(9.5, 700))
                // FlowRow sizes chips to fit their text, so a long name is capped here, short of
                // a 390 pt phone's row.
                Text(s.name)
                    .font(TaborFont.grotesk(13, 600))
                    .lineLimit(1)
                    .frame(maxWidth: 200, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Mono("\(count)", size: 11, weight: 500, spacing: 0, color: on ? Palette.bg.opacity(0.65) : Palette.faint)
            }
            .foregroundStyle(on ? Palette.bg : Palette.ink)
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .background(on ? Palette.ink : Palette.chip, in: Capsule())
            .overlay(Capsule().stroke(Palette.ink.opacity(on ? 0 : 0.2)))
        }
        .buttonStyle(RowPressStyle())
        .contextMenu {
            Button(String(localized: "Rename"), systemImage: "pencil") {
                name = s.name
                naming = s.targets
            }
            Button(String(localized: "Delete"), systemImage: "trash", role: .destructive) {
                withAnimation(.snappy) { saved.remove(s.targets) }
            }
        }
        .accessibilityLabel("\(s.name), \(count) out now")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func trailingNote(_ text: String) -> some View {
        Text(text)
            .font(TaborFont.grotesk(12))
            .foregroundStyle(Palette.faint)
            .lines(big: 3)
            .minimumScaleFactor(0.8)
    }

    /// Length, drive, floor, paint and Solaris generation. Only what this type has: trams have
    /// no drive or generation in the fleet file (and one painted set), and no bus is 30 m long.
    @ViewBuilder
    private func specs(picked: HuntTargets, running: [WantedPin]) -> some View {
        let models = catalog.models.filter { picked.kind == nil || $0.kind == picked.kind }
        let all = models.flatMap { [$0.specs].compactMap { $0 } + $0.variants.map(\.specs) }
        let lengths = HuntTargets.LengthBand.allCases.filter { b in all.contains { $0.length.map(HuntTargets.LengthBand.of) == b } }
        let drives = ModelSpecs.Drive.allCases.filter { d in all.contains { $0.drive == d } }
        let floors = ModelSpecs.Floor.allCases.filter { f in all.contains { $0.floor == f } }
        let specsOut = running.map { $0.model.specs(of: $0.vehicle.number) }
        let paints = Livery.allCases.filter { l in models.contains { ($0.liveries ?? [:]).values.contains(l.rawValue) } }
        let paintsOut = running.map { $0.model.livery(of: $0.vehicle.number) }
        let generations = UrbinoGeneration.allCases.reversed().filter { g in models.contains { $0.generations[String(g.rawValue)] != nil } }
        let generationsOut = running.map { $0.model.generation(of: $0.vehicle.number) }

        SectionHeading(String(localized: "LENGTH").sentenceCased)
            .padding(.top, 20)
            .padding(.bottom, 8)
        FlowRow(spacing: 7) {
            ForEach(lengths, id: \.self) { b in
                specChip(b.name.sentenceCased, count: specsOut.filter { $0?.length.map(HuntTargets.LengthBand.of) == b }.count,
                         on: picked.lengths.contains(b)) { targets.lengths.formSymmetricDifference([b]) }
            }
        }
        if !drives.isEmpty {
            SectionHeading(String(localized: "DRIVE").sentenceCased) {
                if picked.kind == nil { trailingNote(String(localized: "BUSES").sentenceCased) }
            }
            .padding(.top, 20)
            .padding(.bottom, 8)
            FlowRow(spacing: 7) {
                ForEach(drives, id: \.self) { d in
                    let label = d == .cng || d == .lng ? d.name : d.name.sentenceCased
                    specChip(label, count: specsOut.filter { $0?.drive == d }.count,
                             on: picked.drives.contains(d)) { targets.drives.formSymmetricDifference([d]) }
                }
            }
        }
        SectionHeading(String(localized: "FLOOR").sentenceCased)
            .padding(.top, 20)
            .padding(.bottom, 8)
        FlowRow(spacing: 7) {
            ForEach(floors, id: \.self) { f in
                specChip(f.name, count: specsOut.filter { $0?.floor == f }.count,
                         on: picked.floors.contains(f)) { targets.floors.formSymmetricDifference([f]) }
            }
        }
        if !paints.isEmpty {
            SectionHeading(String(localized: "PAINT").sentenceCased) {
                // Buses only, until a tram has a paint of its own (#1388+1389 since 2026-11-09).
                if picked.kind == nil, !models.contains(where: { $0.kind == .tram && !($0.liveries ?? [:]).isEmpty }) {
                    trailingNote(String(localized: "BUSES").sentenceCased)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 8)
            FlowRow(spacing: 7) {
                ForEach(paints, id: \.self) { l in
                    let label = l == .autosanPrototype ? String(localized: "Autosan prototype") : l.name.sentenceCased
                    specChip(label, count: paintsOut.filter { $0 == l }.count,
                             on: picked.paints.contains(l)) { targets.paints.formSymmetricDifference([l]) }
                }
            }
        }
        if !generations.isEmpty {
            SectionHeading("Solaris generation") {
                if picked.kind == nil { trailingNote(String(localized: "BUSES").sentenceCased) }
            }
            .padding(.top, 20)
            .padding(.bottom, 8)
            FlowRow(spacing: 7) {
                ForEach(generations, id: \.self) { g in
                    specChip("Urbino \(g.roman)", count: generationsOut.filter { $0 == g }.count,
                             on: picked.generations.contains(g)) { targets.generations.formSymmetricDifference([g]) }
                }
            }
        }
    }

    private func specChip(_ text: String, count: Int, on: Bool, toggle: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.tick()
            withAnimation(.snappy) { toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(text)
                    .font(TaborFont.grotesk(13, 600))
                    .foregroundStyle(on ? Palette.bg : Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Mono("\(count)", size: 11, weight: 500, spacing: 0, color: on ? Palette.bg.opacity(0.65) : Palette.faint)
                    .fixedSize()
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .background(on ? Palette.ink : Palette.chip, in: Capsule())
            .overlay(Capsule().stroke(Palette.ink.opacity(on ? 0 : 0.2)))
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("\(text), \(count) out now")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// One of BUS / TRAM, or neither: tapping the lit one goes back to both.
    private func kindChip(_ k: VehicleKind, count: Int, on: Bool) -> some View {
        Button {
            Haptics.shared.tick()
            withAnimation(.snappy) {
                targets.kind = on ? nil : k
                // A model of the other kind could never match any more: drop it.
                if !on { targets.models = targets.models.filter { catalog.model(id: $0)?.kind == k } }
                // Trams have no drive, paint or generation in the fleet file: they'd match nothing.
                if !on, k == .tram { targets.drives = []; targets.paints = []; targets.generations = [] }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: k == .bus ? "bus.fill" : "tram.fill")
                    .font(TaborFont.system(11, 700))
                Text((k == .bus ? String(localized: "BUSES") : String(localized: "TRAMS")).sentenceCased)
                    .font(TaborFont.grotesk(13, 600))
                    .lineLimit(1)
                Mono("\(count)", size: 11, weight: 500, spacing: 0, color: on ? Palette.bg.opacity(0.65) : Palette.faint)
                    .fixedSize()
            }
            .foregroundStyle(on ? Palette.bg : Palette.ink)
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .background(on ? Palette.ink : Palette.chip, in: Capsule())
            .overlay(Capsule().stroke(Palette.ink.opacity(on ? 0 : 0.2)))
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel(k == .bus ? "Buses only, \(count) out now" : "Trams only, \(count) out now")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tierChip(_ t: Tier, count: Int, on: Bool) -> some View {
        Button {
            Haptics.shared.tick()
            withAnimation(.snappy) { targets.tiers.formSymmetricDifference([t]) }
        } label: {
            HStack(spacing: 6) {
                TierSymbol(tier: t, size: 10, color: on ? t.onMapColor : t.mapColor)
                    .accessibilityHidden(true)
                Text(t.name.sentenceCased)
                    .font(TaborFont.grotesk(13, 600))
                    .foregroundStyle(on ? t.onMapColor : t.mapColor)
                    .lineLimit(1)
                Mono("\(count)", size: 11, weight: 500, spacing: 0, color: on ? t.onMapColor.opacity(0.65) : Palette.faint)
                    .fixedSize()
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .background(on ? t.mapColor : Palette.chip, in: Capsule())
            .overlay(Capsule().stroke(t.mapColor.opacity(on ? 0 : 0.3)))
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("\(t.name.sentenceCased), \(count) out now")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func modelRow(_ m: VehicleModel, out: [WantedPin], on: Bool) -> some View {
        let nearest = hasFix ? out.map(\.distance).min() : nil
        return Button {
            Haptics.shared.detent()
            withAnimation(.snappy) { targets.models.formSymmetricDifference([m.id]) }
        } label: {
            HStack(spacing: 10) {
                if !type.isHuge { KindTag(kind: m.kind) }
                VStack(alignment: .leading, spacing: 3) {
                    if type.isHuge { KindTag(kind: m.kind).padding(.bottom, 3) }
                    Text(m.name)
                        .font(TaborFont.grotesk(15, 600))
                        .lines(big: 2)
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.85)
                    let facts = type.isHuge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 7))
                    facts {
                        TierName(tier: m.tier, size: 9.5, spacing: 0.1, color: m.tier.mapColor)
                            .fixedSize()
                        Mono(Self.outText(out.count, nearest: nearest), size: 9.5,
                             color: out.isEmpty ? Palette.faint : Palette.sub)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(TaborFont.system(20, 400))
                    .foregroundStyle(on ? Palette.radar : Palette.ghost)
                    .contentTransition(.symbolEffect(.replace))
            }
            .foregroundStyle(Palette.ink)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(on ? Palette.radar.opacity(0.08) : Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Palette.radar.opacity(0.5) : Palette.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Data

    /// Search matches every word anywhere in the name or ZTM code, ignoring case and accents
    /// ("guleryuz cobra" finds the Güleryüz Cobra GD272). Only the type picked, if one is.
    private func shownModels(kind: VehicleKind?) -> [VehicleModel] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return order.compactMap(catalog.model(id:)).filter { m in
            !m.works && (kind == nil || m.kind == kind) && words.allSatisfy { w in m.name.localizedStandardContains(w) || (m.code ?? "").localizedStandardContains(w) }
        }
    }

    /// "2 OUT · NEAREST 1.2 KM", or "NONE OUT NOW".
    private static func outText(_ count: Int, nearest: Double?) -> String {
        guard count > 0 else { return String(localized: "NONE OUT NOW") }
        guard let nearest else { return String(localized: "\(count) OUT") }
        return String(localized: "\(count) OUT · NEAREST \(HuntDistance.text(nearest))")
    }

    /// What you'd picked before first; then models out on the road now, rarest first and
    /// nearest within a rarity; then the rest, regular stock before vintage, test and works, by name.
    private static func initialOrder(_ models: [VehicleModel], running: [WantedPin], picked: Set<String>) -> [String] {
        let nearest = Dictionary(running.map { ($0.model.id, $0.distance) }, uniquingKeysWith: min)
        return models.sorted { a, b in
            let pa = picked.contains(a.id), pb = picked.contains(b.id)
            if pa != pb { return pa }
            let na = nearest[a.id], nb = nearest[b.id]
            if (na != nil) != (nb != nil) { return na != nil }
            if let na, let nb {
                let ra = Wanted.huntRank(a.tier), rb = Wanted.huntRank(b.tier)
                if ra != rb { return ra < rb }
                if na != nb { return na < nb }
            } else if a.regular != b.regular {
                return a.regular
            }
            return a.name < b.name
        }.map(\.id)
    }
}
