import Foundation
import OSLog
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

    private static let historyLogger = Logger(subsystem: "com.kotonou.app", category: "SearchHistory")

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
    /// Always checks `KotoVN_History` -> `Kotonou_History` merge-safely even if `legacyMigrationDoneKey`
    /// was previously set while leaving an empty `Kotonou_History/search_history_v2.json`.
    public static func migrateLegacyDataIfNeeded(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        applicationSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil
    ) {
        let resolvedAppSupport = applicationSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first

        if let appSupport = resolvedAppSupport {
            migrateHistoryDirectorySafely(in: appSupport, fileManager: fileManager)
        }

        guard !defaults.bool(forKey: legacyMigrationDoneKey) else { return }
        defer { defaults.set(true, forKey: legacyMigrationDoneKey) }

        if let appSupport = resolvedAppSupport {
            migrateLegacyStoreFiles(in: appSupport, fileManager: fileManager)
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

    private static func migrateHistoryDirectorySafely(in appSupport: URL, fileManager: FileManager) {
        let legacyDir = appSupport.appendingPathComponent("KotoVN_History", isDirectory: true)
        let targetDir = appSupport.appendingPathComponent("Kotonou_History", isDirectory: true)
        let legacyFile = legacyDir.appendingPathComponent("search_history_v2.json")
        let targetFile = targetDir.appendingPathComponent("search_history_v2.json")

        if fileManager.fileExists(atPath: legacyDir.path) && !fileManager.fileExists(atPath: targetDir.path) {
            do {
                try fileManager.moveItem(at: legacyDir, to: targetDir)
                historyLogger.info("Migrated legacy history folder KotoVN_History -> Kotonou_History at \(targetDir.path, privacy: .private)")
            } catch {
                historyLogger.error("Failed to move legacy history folder: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        guard fileManager.fileExists(atPath: legacyFile.path) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let legacyData = try? Data(contentsOf: legacyFile),
              let legacyEntries = try? decoder.decode([SearchHistoryEntry].self, from: legacyData),
              !legacyEntries.isEmpty else {
            return
        }

        var existingEntries: [SearchHistoryEntry] = []
        if fileManager.fileExists(atPath: targetFile.path),
           let targetData = try? Data(contentsOf: targetFile),
           let decodedTarget = try? decoder.decode([SearchHistoryEntry].self, from: targetData) {
            existingEntries = decodedTarget
        }

        var mergedByID = Dictionary(uniqueKeysWithValues: existingEntries.map { ($0.id, $0) })
        var recoveredCount = 0
        for legacy in legacyEntries {
            if let current = mergedByID[legacy.id] {
                var combined = current.lastViewedAt >= legacy.lastViewedAt ? current : legacy
                combined.firstTrackedAt = min(current.firstTrackedAt, legacy.firstTrackedAt)
                combined.lookupCount = max(current.lookupCount, legacy.lookupCount)
                combined.isPinned = current.isPinned || legacy.isPinned
                mergedByID[legacy.id] = combined
            } else {
                mergedByID[legacy.id] = legacy
                recoveredCount += 1
            }
        }

        var merged = Array(mergedByID.values)
        merged.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.lastViewedAt > rhs.lastViewedAt
        }
        if merged.count > SearchHistoryStore.maxEntries {
            let pinned = merged.filter(\.isPinned)
            let unpinned = merged.filter { !$0.isPinned }
            let remaining = max(0, SearchHistoryStore.maxEntries - pinned.count)
            merged = Array(pinned.prefix(SearchHistoryStore.maxEntries)) + Array(unpinned.prefix(remaining))
        }

        do {
            try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let encoded = try encoder.encode(merged)
            try encoded.write(to: targetFile, options: .atomic)
            try? fileManager.removeItem(at: legacyFile)
            historyLogger.info("Merged \(legacyEntries.count) legacy entries (\(recoveredCount) new) from \(legacyFile.path, privacy: .private) into \(targetFile.path, privacy: .private)")
        } catch {
            historyLogger.error("Failed to merge legacy history JSON: \(error.localizedDescription, privacy: .public)")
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
