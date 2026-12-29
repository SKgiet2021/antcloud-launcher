import Foundation
import SwiftUI
import WidgetKit

struct AntcloudEntry: TimelineEntry {
    let date: Date
    let summary: SessionSummary?
    /// Moves the picture on by one frame.
    var tick = 0
}

struct AntcloudProvider: TimelineProvider {
    func placeholder(in context: Context) -> AntcloudEntry {
        AntcloudEntry(date: Date(), summary: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (AntcloudEntry) -> Void) {
        completion(AntcloudEntry(date: Date(), summary: SummaryFile.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AntcloudEntry>) -> Void) {
        // A new frame every minute until the file is read again.
        let now = Date(), summary = SummaryFile.read()
        let entries = (0..<15).map { AntcloudEntry(date: now.addingTimeInterval(Double($0) * 60), summary: summary, tick: $0) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
    }
}

struct AntcloudWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AntcloudEntry

    var body: some View {
        SpaceWidgetView(summary: entry.summary, tick: entry.tick, wide: family == .systemMedium)
            .containerBackground(for: .widget) {
                SpaceSky(flying: SpaceScene.flies(entry.summary?.state), trouble: entry.summary?.state == .problem, tick: entry.tick)
            }
    }
}

struct AntcloudWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AntcloudWidget", provider: AntcloudProvider()) { entry in
            AntcloudWidgetView(entry: entry)
        }
        .configurationDisplayName("Antcloud")
        .description("Shows your PC and the time left.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

@main
struct AntcloudWidgetBundle: WidgetBundle {
    var body: some Widget {
        AntcloudWidget()
    }
}
