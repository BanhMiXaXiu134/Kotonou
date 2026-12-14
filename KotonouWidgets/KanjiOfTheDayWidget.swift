import SwiftUI
import WidgetKit

public struct KanjiOfTheDayEntry: TimelineEntry {
    public let date: Date
    public let kanji: DailyKanjiSnapshot
}

public struct KanjiOfTheDayProvider: TimelineProvider {
    public init() {}

    public func placeholder(in context: Context) -> KanjiOfTheDayEntry {
        KanjiOfTheDayEntry(date: Date(), kanji: .placeholder)
    }

    public func getSnapshot(in context: Context, completion: @escaping (KanjiOfTheDayEntry) -> Void) {
        completion(KanjiOfTheDayEntry(date: Date(), kanji: WidgetKanjiReader.kanjiOfTheDay()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<KanjiOfTheDayEntry>) -> Void) {
        let now = Date()
        let entry = KanjiOfTheDayEntry(date: now, kanji: WidgetKanjiReader.kanjiOfTheDay(for: now))
        let nextMidnight = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now)
        completion(Timeline(entries: [entry], policy: .after(nextMidnight)))
    }
}

public struct KanjiOfTheDayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    public let entry: KanjiOfTheDayEntry

    private var deepLinkURL: URL? {
        let encoded = entry.kanji.literal.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.kanji.literal
        return URL(string: "kotonou://kanji/\(encoded)")
    }

    public var body: some View {
        Group {
            if family == .systemSmall {
                smallLayout
            } else {
                mediumLayout
            }
        }
        .widgetURL(deepLinkURL)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Hán tự hôm nay")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let jlpt = entry.kanji.jlptLevel {
                    Text("N\(jlpt)")
                        .font(.caption2.bold())
                        .foregroundStyle(Color.accentColor)
                }
            }

            Spacer()

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.kanji.literal)
                    .font(.system(size: 42, weight: .bold))
                Text(entry.kanji.hanViet)
                    .font(.headline.bold())
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }

            Text(entry.kanji.meaningVi)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(4)
    }

    private var mediumLayout: some View {
        HStack(spacing: 14) {
            Text(entry.kanji.literal)
                .font(.system(size: 56, weight: .bold))
                .frame(width: 84, height: 84)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(entry.kanji.hanViet)
                        .font(.title3.bold())
                        .foregroundStyle(Color.accentColor)
                    if let jlpt = entry.kanji.jlptLevel {
                        Text("N\(jlpt)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                }

                Text(entry.kanji.meaningVi)
                    .font(.subheadline)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if !entry.kanji.onyomi.isEmpty {
                        Text("On: \(entry.kanji.onyomi.prefix(2).joined(separator: ", "))")
                    }
                    if !entry.kanji.kunyomi.isEmpty {
                        Text("Kun: \(entry.kanji.kunyomi.prefix(2).joined(separator: ", "))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(4)
    }
}

public struct KanjiOfTheDayWidget: Widget {
    public let kind: String = "KanjiOfTheDayWidget"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: KanjiOfTheDayProvider()) { entry in
            KanjiOfTheDayWidgetView(entry: entry)
        }
        .configurationDisplayName("Kotonou · Hán tự hôm nay")
        .description("Học một chữ Kanji mới mỗi ngày kèm Âm Hán Việt.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
