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

    // Legacy KotoVN migration compatibility
    private static let legacyMigrationDoneKey = "kotonou_legacy_data_migrated_v1"
    private static let legacyStorePrefix = "KotoVN.store"
    private static let legacyDefaultStorePrefix = "default.store"
    private static let targetStorePrefix = "Kotonou.store"
    private static let legacyTranslationKeyPrefix = "kotovn.vi_translation."
    private static let targetTranslationKeyPrefix = "kotonou.vi_translation."

    private static let legacyDefaultsKeyMapping: [(legacy: String, current: String)] = [
        ("kotovn_supabase_url", "kotonou_supabase_url"),
        ("kotovn_supabase_anon_key", "kotonou_supabase_anon_key"),
        ("kotovn_author_name", "kotonou_author_name"),
        ("kotovn_anonymous_device_id", "kotonou_anonymous_device_id"),
        ("kotovn_supabase_last_sync_iso", "kotonou_supabase_last_sync_iso"),
        ("kotovn_study_stamp_days", "kotonou_study_stamp_days"),
        ("kotovn_history_v2_migrated", "kotonou_history_v2_migrated"),
        ("kotovn.widget.studySummary.v1", "kotonou.widget.studySummary.v1")
    ]

    /// Migrates legacy KotoVN stores, caches, and UserDefaults keys once before initializing SwiftData.
    public static func migrateLegacyDataIfNeeded(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        applicationSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) {
        guard !defaults.bool(forKey: legacyMigrationDoneKey) else { return }
        defer { defaults.set(true, forKey: legacyMigrationDoneKey) }

        if let appSupport = applicationSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            migrateLegacyStoreFiles(in: appSupport, fileManager: fileManager)
            migrateDirectoryIfNeeded(
                from: appSupport.appendingPathComponent("KotoVN_History", isDirectory: true),
                to: appSupport.appendingPathComponent("Kotonou_History", isDirectory: true),
                fileManager: fileManager
            )
            migrateDirectoryIfNeeded(
                from: appSupport.appendingPathComponent("KotoVN", isDirectory: true),
                to: appSupport.appendingPathComponent("Kotonou", isDirectory: true),
                fileManager: fileManager
            )
        }

        if let caches = cachesDirectory
            ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            migrateDirectoryIfNeeded(
                from: caches.appendingPathComponent("KotoVN_TTS", isDirectory: true),
                to: caches.appendingPathComponent("Kotonou_TTS", isDirectory: true),
                fileManager: fileManager
            )
            migrateDirectoryIfNeeded(
                from: caches.appendingPathComponent("KotoVN_Handwriting", isDirectory: true),
                to: caches.appendingPathComponent("Kotonou_Handwriting", isDirectory: true),
                fileManager: fileManager
            )
        }

        for pair in legacyDefaultsKeyMapping {
            if defaults.object(forKey: pair.current) == nil,
               let legacyValue = defaults.object(forKey: pair.legacy) {
                defaults.set(legacyValue, forKey: pair.current)
            }
        }

        let snapshot = defaults.dictionaryRepresentation()
        for (key, value) in snapshot where key.hasPrefix(legacyTranslationKeyPrefix) {
            let suffix = String(key.dropFirst(legacyTranslationKeyPrefix.count))
            let newKey = targetTranslationKeyPrefix + suffix
            if defaults.object(forKey: newKey) == nil {
                defaults.set(value, forKey: newKey)
            }
        }
    }

    private static func migrateLegacyStoreFiles(in directory: URL, fileManager: FileManager) {
        let targetStoreURL = directory.appendingPathComponent(targetStorePrefix)
        guard !fileManager.fileExists(atPath: targetStoreURL.path) else { return }

        let legacyNamedURL = directory.appendingPathComponent(legacyStorePrefix)
        let sourcePrefix: String?
        if fileManager.fileExists(atPath: legacyNamedURL.path) {
            sourcePrefix = legacyStorePrefix
        } else if fileManager.fileExists(atPath: directory.appendingPathComponent(legacyDefaultStorePrefix).path) {
            sourcePrefix = legacyDefaultStorePrefix
        } else {
            sourcePrefix = nil
        }

        guard let sourcePrefix else { return }
        for suffix in ["", "-wal", "-shm"] {
            let src = directory.appendingPathComponent(sourcePrefix + suffix)
            let dst = directory.appendingPathComponent(targetStorePrefix + suffix)
            if fileManager.fileExists(atPath: src.path), !fileManager.fileExists(atPath: dst.path) {
                try? fileManager.moveItem(at: src, to: dst)
            }
        }
    }

    private static func migrateDirectoryIfNeeded(from source: URL, to destination: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: source.path),
              !fileManager.fileExists(atPath: destination.path) else {
            return
        }
        try? fileManager.moveItem(at: source, to: destination)
    }

    /// Creates the SwiftData `ModelContainer`.
    /// Defaults to local-only (`cloudKitDatabase: .none`) so personal-team builds work without CloudKit entitlements.
    public static func makeContainer(
        inMemory: Bool = false,
        enableCloudKit: Bool = false
    ) throws -> ModelContainer {
        let config = ModelConfiguration(
            "Kotonou",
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
