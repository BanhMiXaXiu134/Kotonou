import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

public struct WidgetStudySummary: Codable, Sendable, Equatable {
    public let dueCount: Int
    public let totalSavedCount: Int
    public let updatedAt: Date

    public init(dueCount: Int, totalSavedCount: Int, updatedAt: Date = Date()) {
        self.dueCount = dueCount
        self.totalSavedCount = totalSavedCount
        self.updatedAt = updatedAt
    }
}

/// Shared App Group storage synchronizing SRS study counts between the main app and WidgetKit.
public enum WidgetSummaryStore {
    public static let appGroupIdentifier = "group.com.personal.kotonou"
    public static let srsWidgetKind = "SRSStudyPulseWidget"
    private static let summaryKey = "kotonou.widget.studySummary.v1"

    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    public static func load() -> WidgetStudySummary {
        guard let data = sharedDefaults.data(forKey: summaryKey),
              let decoded = try? JSONDecoder().decode(WidgetStudySummary.self, from: data) else {
            return WidgetStudySummary(dueCount: 0, totalSavedCount: 0)
        }
        return decoded
    }

    public static func save(_ summary: WidgetStudySummary) {
        guard let data = try? JSONEncoder().encode(summary) else { return }
        sharedDefaults.set(data, forKey: summaryKey)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: srsWidgetKind)
        #endif
    }
}
