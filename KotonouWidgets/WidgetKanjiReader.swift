import Foundation

public struct DailyKanjiSnapshot: Codable, Sendable, Equatable {
    public let literal: String
    public let hanViet: String
    public let onyomi: [String]
    public let kunyomi: [String]
    public let meaningVi: String
    public let jlptLevel: Int?

    public static let placeholder = DailyKanjiSnapshot(
        literal: "学",
        hanViet: "HỌC",
        onyomi: ["ガク"],
        kunyomi: ["まな.ぶ"],
        meaningVi: "học tập, khoa học, trường học",
        jlptLevel: 5
    )
}

/// Lightweight JSON reader for `widget_kanji.json` bundled inside `KotonouWidgets`
/// (avoids duplicating the full `dictionary.sqlite` inside the widget extension).
public enum WidgetKanjiReader {
    public static func kanjiOfTheDay(for date: Date = Date(), calendar: Calendar = .current) -> DailyKanjiSnapshot {
        guard let url = Bundle.main.url(forResource: "widget_kanji", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([DailyKanjiSnapshot].self, from: data),
              !entries.isEmpty else {
            return .placeholder
        }

        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let year = calendar.component(.year, from: date)
        let index = abs((year * 366 + dayOfYear) % entries.count)
        return entries[index]
    }
}
