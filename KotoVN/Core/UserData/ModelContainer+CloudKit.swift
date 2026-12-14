import Foundation
import SwiftData

public enum UserDataStore {
    public static let schema = Schema([
        Notebook.self,
        SavedItem.self,
        SearchHistoryItem.self,
        TranslationHistoryItem.self,
        UserEntryNote.self,
        CommunityMeaningCache.self
    ])

    /// Creates the SwiftData `ModelContainer`.
    /// Defaults to local-only (`cloudKitDatabase: .none`) so personal-team builds work without CloudKit entitlements.
    public static func makeContainer(
        inMemory: Bool = false,
        enableCloudKit: Bool = false
    ) throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            cloudKitDatabase: (!inMemory && enableCloudKit) ? .automatic : .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// Ensures a default notebook exists on first launch.
    @MainActor
    public static func ensureDefaultNotebookIfNeeded(in context: ModelContext) {
        let descriptor = FetchDescriptor<Notebook>()
        let existingCount = (try? context.fetchCount(descriptor)) ?? 0
        if existingCount == 0 {
            let defaultNotebook = Notebook(name: "Yêu thích", icon: "heart.fill")
            context.insert(defaultNotebook)
            try? context.save()
        }
    }
}
