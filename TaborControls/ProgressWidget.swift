import SwiftUI
import UIKit
import WidgetKit

/// Home and Lock Screen widget: streak, vehicles caught out of the fleet, latest sticker.
struct ProgressWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.widgetKind, provider: ProgressProvider()) { entry in
            FamilyReader { ProgressWidgetView(entry: entry, family: $0) }
                .containerBackground(for: .widget) { WidgetPalette.bg }
        }
        .configurationDisplayName("Your book")
        .description("Your streak, how much of the fleet you've caught and your latest sticker.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

/// The widget views take their family as a parameter (the app draws them too); this hands it over.
struct FamilyReader<Content: View>: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @ViewBuilder let content: (WidgetFamily) -> Content

    var body: some View {
        switch family {
        case .accessoryInline, .accessoryCircular, .accessoryRectangular:
            content(family)
        default:
            content(family)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    // iOS lightens the container background to a grey gradient but leaves the
                    // content alone, so half of the black is painted back here, out past the
                    // margins (the widget's shape clips it): all of it looked like a hole beside
                    // other widgets. Not on clear, tinted or StandBy screens.
                    if mode == .fullColor, showsBackground { WidgetPalette.bg.opacity(0.5).padding(-40) }
                }
        }
    }
}

struct ProgressProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProgressEntry {
        ProgressEntry(date: .now, snapshot: .placeholder, image: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (ProgressEntry) -> Void) {
        completion(context.isPreview && WidgetSnapshot.load() == nil ? placeholder(in: context) : current(at: .now))
    }

    /// The app reloads the timeline after every catch; between catches only midnight
    /// changes anything (the streak goes at-risk, then lapses).
    func getTimeline(in context: Context, completion: @escaping (Timeline<ProgressEntry>) -> Void) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let midnights = (1...2).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
        let entries = [current(at: .now)] + midnights.map { current(at: $0) }
        let next = entries[0].snapshot == .empty ? Date.now.addingTimeInterval(900) : midnights.last!
        completion(Timeline(entries: entries, policy: .after(next)))
    }

    private func current(at date: Date) -> ProgressEntry {
        let snapshot = WidgetSnapshot.load() ?? .empty
        let image = snapshot.hasImage ? WidgetSnapshot.imageURL.flatMap { UIImage(contentsOfFile: $0.path) } : nil
        return ProgressEntry(date: date, snapshot: snapshot, image: image)
    }
}
