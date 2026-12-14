import Foundation
import SwiftData

public extension WidgetSummaryStore {
    @MainActor
    static func syncFromContext(_ context: ModelContext, now: Date = Date()) {
        let totalDescriptor = FetchDescriptor<SavedItem>()
        let dueDescriptor = FetchDescriptor<SavedItem>(
            predicate: #Predicate<SavedItem> { item in
                item.nextReviewDate <= now
            }
        )
        let totalCount = (try? context.fetchCount(totalDescriptor)) ?? 0
        let dueCount = (try? context.fetchCount(dueDescriptor)) ?? 0
        save(WidgetStudySummary(dueCount: dueCount, totalSavedCount: totalCount, updatedAt: now))
    }
}
