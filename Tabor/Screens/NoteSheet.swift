import SwiftUI

/// The caught vehicle's note, from the reveal's banner: the vehicle page's card, so the sources
/// and IN POLISH come with it. As tall as the note, up to most of the screen; a longer one scrolls.
struct NoteSheet: View {
    let title: String
    let number: Int
    let note: VehicleNote?
    let remark: VehicleRemark?
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 300
    @State private var topChrome: CGFloat = 56

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(TaborFont.grotesk(22, 700))
                        .em(-0.02, size: 22)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    NotesCard(note: note, remark: remark)
                        .padding(.top, 14)
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 22)
                .fitScrollWidth()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { if $0 > 0 { topChrome = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.bg)
            .navigationTitle(Text(verbatim: "\(String(localized: "NOTE").sentenceCased) · \(FleetNumber.isCoded(number) ? "" : "#")\(FleetNumber.label(number))"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
        .tint(Palette.yellow)
        .presentationDetents([.height(max(200, min(height + topChrome, Self.screenHeight * 0.8)))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .environment(\.colorScheme, .dark)
    }

    private static var screenHeight: CGFloat {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .compactMap(\.keyWindow)
            .first?.bounds.height ?? 800
    }
}
