import SwiftUI
import WidgetKit

public struct SRSStudyPulseEntry: TimelineEntry {
    public let date: Date
    public let summary: WidgetStudySummary
}

public struct SRSStudyPulseProvider: TimelineProvider {
    public init() {}

    public func placeholder(in context: Context) -> SRSStudyPulseEntry {
        SRSStudyPulseEntry(date: Date(), summary: WidgetStudySummary(dueCount: 12, totalSavedCount: 48))
    }

    public func getSnapshot(in context: Context, completion: @escaping (SRSStudyPulseEntry) -> Void) {
        completion(SRSStudyPulseEntry(date: Date(), summary: WidgetSummaryStore.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<SRSStudyPulseEntry>) -> Void) {
        let now = Date()
        let entry = SRSStudyPulseEntry(date: now, summary: WidgetSummaryStore.load())
        let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }
}

public struct SRSStudyPulseWidgetView: View {
    public let entry: SRSStudyPulseEntry

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Ôn tập SRS", systemImage: "rectangle.stack.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Spacer()

            Text("\(entry.summary.dueCount)")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(entry.summary.dueCount > 0 ? Color.orange : Color.green)

            Text(entry.summary.dueCount > 0 ? "thẻ cần ôn hôm nay" : "đã hoàn thành hôm nay")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)

            Text("Tổng \(entry.summary.totalSavedCount) thẻ đã lưu")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(4)
        .widgetURL(URL(string: "kotonou://review"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

public struct SRSStudyPulseWidget: Widget {
    public let kind: String = WidgetSummaryStore.srsWidgetKind

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SRSStudyPulseProvider()) { entry in
            SRSStudyPulseWidgetView(entry: entry)
        }
        .configurationDisplayName("Kotonou · Nhịp ôn tập SRS")
        .description("Theo dõi số thẻ Flashcard đến hạn cần ôn tập.")
        .supportedFamilies([.systemSmall])
    }
}
