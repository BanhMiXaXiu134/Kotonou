import Foundation
import Observation

public struct StudyStampDay: Identifiable, Sendable, Equatable {
    public let id: String // yyyy-MM-dd
    public let weekdayLabel: String // T2..CN
    public let isStamped: Bool
    public let isToday: Bool
    public let isFuture: Bool
}

public struct DojoRank: Sendable, Equatable {
    public let titleVi: String
    public let kanji: String
    public let levelIndex: Int
    public let nextMilestoneScore: Int
    public let currentScore: Int
}

/// Persists daily study attendance stamps (`yyyy-MM-dd`) for the Weekly Hanko Stamp Card
/// and computes the learner's Japanese Dojo Rank.
@MainActor
@Observable
public final class StudyStampStore {
    public static let shared = StudyStampStore()

    private let defaults: UserDefaults
    private let storageKey = "kotonou_study_stamp_days"

    public private(set) var stampedDayKeys: Set<String> = []
    public private(set) var lastStampedAnimationTick: Int = 0
    public private(set) var newlyStampedKey: String?

    private static let isoDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: storageKey) ?? []
        self.stampedDayKeys = Set(saved)
    }

    public func recordStudyToday(now: Date = Date()) {
        let key = Self.dayKey(for: now)
        if stampedDayKeys.insert(key).inserted {
            persist()
            newlyStampedKey = key
            lastStampedAnimationTick += 1
        }
    }

    public func syncReviewedDates(_ dates: [Date]) {
        var changed = false
        for date in dates {
            let key = Self.dayKey(for: date)
            if stampedDayKeys.insert(key).inserted {
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    public func isStampedToday(now: Date = Date()) -> Bool {
        stampedDayKeys.contains(Self.dayKey(for: now))
    }

    public var totalStampedDays: Int {
        stampedDayKeys.count
    }

    public func currentStreakDays(asOf now: Date = Date()) -> Int {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        var cursor = todayStart
        let todayKey = Self.dayKey(for: todayStart)
        if !stampedDayKeys.contains(todayKey) {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: todayStart),
                  stampedDayKeys.contains(Self.dayKey(for: yesterday)) else {
                return 0
            }
            cursor = yesterday
        }

        var streak = 0
        while stampedDayKeys.contains(Self.dayKey(for: cursor)) {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    public func currentWeekDays(asOf now: Date = Date()) -> [StudyStampDay] {
        var cal = Calendar.current
        cal.firstWeekday = 2 // Monday
        let todayStart = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: todayStart) // 1 = Sun, 2 = Mon...
        let offsetFromMonday = (weekday + 5) % 7
        guard let monday = cal.date(byAdding: .day, value: -offsetFromMonday, to: todayStart) else {
            return []
        }

        let labels = ["T2", "T3", "T4", "T5", "T6", "T7", "CN"]
        let todayKey = Self.dayKey(for: todayStart)

        return (0..<7).compactMap { idx in
            guard let date = cal.date(byAdding: .day, value: idx, to: monday) else { return nil }
            let key = Self.dayKey(for: date)
            return StudyStampDay(
                id: key,
                weekdayLabel: labels[idx],
                isStamped: stampedDayKeys.contains(key),
                isToday: key == todayKey,
                isFuture: date > todayStart
            )
        }
    }

    public func dojoRank(savedCount: Int, totalReviews: Int) -> DojoRank {
        let score = savedCount + totalReviews * 2 + totalStampedDays * 5
        switch score {
        case ..<25:
            return DojoRank(titleVi: "Nhập môn", kanji: "入門", levelIndex: 1, nextMilestoneScore: 25, currentScore: score)
        case 25..<80:
            return DojoRank(titleVi: "Sơ cấp", kanji: "初級", levelIndex: 2, nextMilestoneScore: 80, currentScore: score)
        case 80..<200:
            return DojoRank(titleVi: "Trung cấp", kanji: "中級", levelIndex: 3, nextMilestoneScore: 200, currentScore: score)
        case 200..<450:
            return DojoRank(titleVi: "Thượng cấp", kanji: "上級", levelIndex: 4, nextMilestoneScore: 450, currentScore: score)
        default:
            return DojoRank(titleVi: "Đạt nhân", kanji: "達人", levelIndex: 5, nextMilestoneScore: max(500, score), currentScore: score)
        }
    }

    public static func dayKey(for date: Date) -> String {
        isoDayFormatter.string(from: date)
    }

    private func persist() {
        let sorted = stampedDayKeys.sorted().suffix(400)
        defaults.set(Array(sorted), forKey: storageKey)
    }
}
