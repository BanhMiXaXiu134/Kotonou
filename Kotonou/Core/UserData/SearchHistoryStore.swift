import Foundation
import Observation
import OSLog
import SwiftData

public enum HistoryEntryKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case vocab
    case kanji
    case grammar
    case query

    public var id: String { rawValue }

    public var shortBadge: String {
        switch self {
        case .vocab: return "Từ"
        case .kanji: return "Hán"
        case .grammar: return "Ngữ"
        case .query: return "Tìm"
        }
    }

    public var fullLabel: String {
        switch self {
        case .vocab: return "Từ vựng"
        case .kanji: return "Hán tự"
        case .grammar: return "Ngữ pháp"
        case .query: return "Từ khoá"
        }
    }
}

public struct SearchHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: HistoryEntryKind
    public let entryId: Int64?
    public let title: String
    public let reading: String?
    public let hanViet: String?
    public let meaning: String?
    public let jlptLevel: Int?
    public var firstTrackedAt: Date
    public var lastViewedAt: Date
    public var lookupCount: Int
    public var isPinned: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, entryId, title, reading, hanViet, meaning, jlptLevel
        case firstTrackedAt, lastViewedAt, lookupCount, isPinned
    }

    public init(
        id: String,
        kind: HistoryEntryKind,
        entryId: Int64?,
        title: String,
        reading: String?,
        hanViet: String?,
        meaning: String?,
        jlptLevel: Int?,
        firstTrackedAt: Date? = nil,
        lastViewedAt: Date = Date(),
        lookupCount: Int = 1,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.entryId = entryId
        self.title = title
        self.reading = reading
        self.hanViet = hanViet
        self.meaning = meaning
        self.jlptLevel = jlptLevel
        self.firstTrackedAt = firstTrackedAt ?? lastViewedAt
        self.lastViewedAt = lastViewedAt
        self.lookupCount = lookupCount
        self.isPinned = isPinned
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.kind = try container.decode(HistoryEntryKind.self, forKey: .kind)
        self.entryId = try container.decodeIfPresent(Int64.self, forKey: .entryId)
        self.title = try container.decode(String.self, forKey: .title)
        self.reading = try container.decodeIfPresent(String.self, forKey: .reading)
        self.hanViet = try container.decodeIfPresent(String.self, forKey: .hanViet)
        self.meaning = try container.decodeIfPresent(String.self, forKey: .meaning)
        self.jlptLevel = try container.decodeIfPresent(Int.self, forKey: .jlptLevel)
        let lastViewed = try container.decode(Date.self, forKey: .lastViewedAt)
        self.lastViewedAt = lastViewed
        self.firstTrackedAt = try container.decodeIfPresent(Date.self, forKey: .firstTrackedAt) ?? lastViewed
        self.lookupCount = try container.decodeIfPresent(Int.self, forKey: .lookupCount) ?? 1
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }

    public var hasDistinctFirstTrackedDay: Bool {
        !Calendar.current.isDate(firstTrackedAt, inSameDayAs: lastViewedAt)
    }

    public func formattedTrackedDate(referenceDate: Date = Date()) -> String {
        if Calendar.current.isDate(lastViewedAt, inSameDayAs: referenceDate) {
            return "Hôm nay · \(Self.timeFormatter.string(from: lastViewedAt))"
        }
        return Self.dayMonthYearFormatter.string(from: lastViewedAt)
    }

    public func formattedFirstTrackedDate() -> String {
        Self.dayMonthYearFormatter.string(from: firstTrackedAt)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayMonthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter
    }()
}

public enum HistoryCategoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Tất cả"
    case vocab = "Từ vựng"
    case kanji = "Hán tự"
    case grammar = "Ngữ pháp"
    case pinned = "Đã ghim"

    public var id: String { rawValue }
}

public enum HistoryDateBucket: String, CaseIterable, Identifiable, Sendable {
    case pinned = "Đã ghim"
    case today = "Hôm nay"
    case yesterday = "Hôm qua"
    case thisWeek = "Tuần này"
    case earlier = "Trước đó"

    public var id: String { rawValue }
}

public enum HistorySortOrder: String, CaseIterable, Identifiable, Sendable {
    case newest = "Mới nhất"
    case oldest = "Cũ nhất"
    case mostLookedUp = "Tra nhiều nhất"

    public var id: String { rawValue }
}

/// Serializes JSON reads and coalesced atomic writes for `SearchHistoryStore` off `@MainActor`.
private actor HistoryDiskActor {
    private let storageURL: URL
    private let logger = Logger(subsystem: "com.kotonou.app", category: "SearchHistory")

    private var pendingSnapshot: [SearchHistoryEntry]?
    private var writeLoopTask: Task<Void, Never>?

    init(storageURL: URL) {
        self.storageURL = storageURL
    }

    func load() -> [SearchHistoryEntry] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            logger.info("No existing search history file at \(self.storageURL.path, privacy: .private); starting empty")
            return []
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([SearchHistoryEntry].self, from: data)
            logger.info("Loaded \(decoded.count) search history entries from \(self.storageURL.path, privacy: .private)")
            return decoded
        } catch {
            logger.error("Failed to load search history from \(self.storageURL.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
            return []
        }
    }

    func enqueueSave(_ entries: [SearchHistoryEntry]) {
        pendingSnapshot = entries
        guard writeLoopTask == nil else { return }
        writeLoopTask = Task {
            await self.drainWrites()
        }
    }

    func flush() async {
        while let task = writeLoopTask {
            await task.value
        }
    }

    private func drainWrites() async {
        while let snapshot = pendingSnapshot {
            pendingSnapshot = nil
            writeSnapshot(snapshot)
        }
        writeLoopTask = nil
    }

    private func writeSnapshot(_ snapshot: [SearchHistoryEntry]) {
        let dir = storageURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            logger.error("Failed to persist search history to \(self.storageURL.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }
}

/// Persistent categorized search & lookup history store backed by
/// `Application Support/Kotonou_History/search_history_v2.json`.
@MainActor
@Observable
public final class SearchHistoryStore {
    public nonisolated static let maxEntries: Int = 100
    private static let legacyMigrationDoneKey = "kotonou_history_v2_migrated"

    private static let logger = Logger(subsystem: "com.kotonou.app", category: "SearchHistory")

    public private(set) var entries: [SearchHistoryEntry] = []
    public private(set) var isLoaded: Bool = false

    private let diskActor: HistoryDiskActor
    private let isDefaultStore: Bool
    private var hasAttemptedLegacyMigration = false
    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Kotonou_History", isDirectory: true)
            .appendingPathComponent("search_history_v2.json")
    }

    public init(storageURL: URL? = nil) {
        let resolvedURL: URL
        if let storageURL {
            resolvedURL = storageURL
            self.isDefaultStore = false
        } else {
            resolvedURL = Self.defaultStorageURL
            self.isDefaultStore = true
        }
        self.diskActor = HistoryDiskActor(storageURL: resolvedURL)
    }

    // MARK: - Async Lifecycle

    public func loadFromDiskAsync() async {
        if isLoaded { return }
        if let existingTask = loadTask {
            await existingTask.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let loaded = await self.diskActor.load()
            if self.entries.isEmpty {
                self.entries = loaded
            } else {
                var mergedByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
                for current in self.entries {
                    if let disk = mergedByID[current.id] {
                        var combined = current.lastViewedAt >= disk.lastViewedAt ? current : disk
                        combined.firstTrackedAt = min(current.firstTrackedAt, disk.firstTrackedAt)
                        combined.lookupCount = max(current.lookupCount, disk.lookupCount)
                        combined.isPinned = current.isPinned || disk.isPinned
                        mergedByID[current.id] = combined
                    } else {
                        mergedByID[current.id] = current
                    }
                }
                self.entries = Array(mergedByID.values)
            }
            self.sortAndTrim()
            self.isLoaded = true
            self.loadTask = nil
        }
        loadTask = task
        await task.value
    }

    public func flushPendingWrites() async {
        await saveTask?.value
        await diskActor.flush()
    }

    // MARK: - Recording

    public func recordSelection(_ selection: DictionarySelection, at date: Date = Date()) {
        let newEntry: SearchHistoryEntry
        switch selection {
        case .vocab(let v):
            let readingText = (!v.reading.isEmpty && v.reading != v.headword) ? v.reading : nil
            let hvText = v.hanViet.trimmingCharacters(in: .whitespacesAndNewlines)
            let meaningText = v.cleanPrimaryGlossVi.trimmingCharacters(in: .whitespacesAndNewlines)
            newEntry = SearchHistoryEntry(
                id: "vocab:\(v.id)",
                kind: .vocab,
                entryId: v.id,
                title: v.headword,
                reading: readingText,
                hanViet: hvText.isEmpty ? nil : hvText,
                meaning: meaningText.isEmpty ? nil : meaningText,
                jlptLevel: v.jlptLevel,
                lastViewedAt: date,
                lookupCount: 1,
                isPinned: false
            )

        case .kanji(let k):
            let readingText = k.onyomi.first ?? k.kunyomi.first
            let hvText = k.hanViet.trimmingCharacters(in: .whitespacesAndNewlines)
            let meaningText = k.cleanMeaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
            newEntry = SearchHistoryEntry(
                id: "kanji:\(k.id)",
                kind: .kanji,
                entryId: k.id,
                title: k.literal,
                reading: readingText,
                hanViet: hvText.isEmpty ? nil : hvText,
                meaning: meaningText.isEmpty ? nil : meaningText,
                jlptLevel: k.jlptLevel,
                lastViewedAt: date,
                lookupCount: 1,
                isPinned: false
            )

        case .grammar(let g):
            let short = VocabEntry.stripEnglishMarker(g.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = VocabEntry.stripEnglishMarker(g.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines)
            let meaningText = short.isEmpty ? fallback : short
            newEntry = SearchHistoryEntry(
                id: "grammar:\(g.id)",
                kind: .grammar,
                entryId: g.id,
                title: g.pattern,
                reading: nil,
                hanViet: nil,
                meaning: meaningText.isEmpty ? nil : meaningText,
                jlptLevel: g.jlptLevel,
                lastViewedAt: date,
                lookupCount: 1,
                isPinned: false
            )
        }

        upsert(newEntry)
    }

    public func recordSubmittedQuery(_ rawQuery: String, resultCount: Int, at date: Date = Date()) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, resultCount > 0 else { return }

        let lowered = trimmed.lowercased()
        // If the most recent entry already corresponds to this exact term/reading, skip adding a duplicate raw `.query`
        if let latest = entries.first,
           latest.kind != .query,
           (latest.title.lowercased() == lowered || latest.reading?.lowercased() == lowered) {
            return
        }

        let queryEntry = SearchHistoryEntry(
            id: "query:\(lowered)",
            kind: .query,
            entryId: nil,
            title: trimmed,
            reading: nil,
            hanViet: nil,
            meaning: nil,
            jlptLevel: nil,
            lastViewedAt: date,
            lookupCount: 1,
            isPinned: false
        )
        upsert(queryEntry)
    }

    // MARK: - Mutations

    public func togglePin(id: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].isPinned.toggle()
        sortAndTrim()
        scheduleSaveToDisk()
    }

    public func delete(id: String) {
        let before = entries.count
        entries.removeAll { $0.id == id }
        guard entries.count != before else { return }
        scheduleSaveToDisk()
    }

    public func clearUnpinned() {
        let before = entries.count
        entries.removeAll { !$0.isPinned }
        guard entries.count != before else { return }
        scheduleSaveToDisk()
    }

    public func clearAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        scheduleSaveToDisk()
    }

    // MARK: - Queries & Grouping

    public func filteredEntries(
        category: HistoryCategoryFilter,
        searchText: String = "",
        sortOrder: HistorySortOrder = .newest
    ) -> [SearchHistoryEntry] {
        let categoryFiltered: [SearchHistoryEntry]
        switch category {
        case .all:
            categoryFiltered = entries
        case .vocab:
            categoryFiltered = entries.filter { $0.kind == .vocab }
        case .kanji:
            categoryFiltered = entries.filter { $0.kind == .kanji }
        case .grammar:
            categoryFiltered = entries.filter { $0.kind == .grammar }
        case .pinned:
            categoryFiltered = entries.filter(\.isPinned)
        }

        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywordFiltered: [SearchHistoryEntry]
        if trimmedSearch.isEmpty {
            keywordFiltered = categoryFiltered
        } else {
            let loweredQuery = trimmedSearch.lowercased()
            let normalizedASCIIQuery = VietnameseNormalizer.normalize(trimmedSearch)
            let kanaQuery = RomajiConverter.isPureASCII(trimmedSearch)
                ? RomajiConverter.toHiragana(trimmedSearch).lowercased()
                : nil
            let normalizedKataToHira = RomajiConverter.katakanaToHiragana(loweredQuery)

            keywordFiltered = categoryFiltered.filter { entry in
                if entry.title.lowercased().contains(loweredQuery) { return true }
                if let reading = entry.reading {
                    let readingLower = reading.lowercased()
                    if readingLower.contains(loweredQuery) || readingLower.contains(normalizedKataToHira) {
                        return true
                    }
                    if let kanaQuery, !kanaQuery.isEmpty,
                       RomajiConverter.katakanaToHiragana(readingLower).contains(kanaQuery) {
                        return true
                    }
                }
                if let kanaQuery, !kanaQuery.isEmpty,
                   RomajiConverter.katakanaToHiragana(entry.title.lowercased()).contains(kanaQuery) {
                    return true
                }
                if let hv = entry.hanViet, !hv.isEmpty {
                    if hv.lowercased().contains(loweredQuery) { return true }
                    if !normalizedASCIIQuery.isEmpty && VietnameseNormalizer.normalize(hv).contains(normalizedASCIIQuery) {
                        return true
                    }
                }
                if let meaning = entry.meaning, !meaning.isEmpty {
                    if meaning.lowercased().contains(loweredQuery) { return true }
                    if !normalizedASCIIQuery.isEmpty && VietnameseNormalizer.normalize(meaning).contains(normalizedASCIIQuery) {
                        return true
                    }
                }
                return false
            }
        }

        return keywordFiltered.sorted(by: sortComparator(for: sortOrder))
    }

    public func groupedSections(
        category: HistoryCategoryFilter,
        searchText: String = "",
        sortOrder: HistorySortOrder = .newest,
        now: Date = Date()
    ) -> [(bucket: HistoryDateBucket, entries: [SearchHistoryEntry])] {
        let filtered = filteredEntries(category: category, searchText: searchText, sortOrder: sortOrder)
        guard !filtered.isEmpty else { return [] }

        if category == .pinned {
            return [(.pinned, filtered)]
        }

        var pinned: [SearchHistoryEntry] = []
        var today: [SearchHistoryEntry] = []
        var yesterday: [SearchHistoryEntry] = []
        var thisWeek: [SearchHistoryEntry] = []
        var earlier: [SearchHistoryEntry] = []

        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: startOfToday)
        let weekStartDate = calendar.date(byAdding: .day, value: -6, to: startOfToday)

        for item in filtered {
            if item.isPinned {
                pinned.append(item)
            } else if calendar.isDate(item.lastViewedAt, inSameDayAs: now) {
                today.append(item)
            } else if let yDate = yesterdayDate, calendar.isDate(item.lastViewedAt, inSameDayAs: yDate) {
                yesterday.append(item)
            } else if let weekStart = weekStartDate, item.lastViewedAt >= weekStart {
                thisWeek.append(item)
            } else {
                earlier.append(item)
            }
        }

        let comparator = sortComparator(for: sortOrder)
        var sections: [(bucket: HistoryDateBucket, entries: [SearchHistoryEntry])] = []
        if !pinned.isEmpty { sections.append((.pinned, pinned.sorted(by: comparator))) }
        if !today.isEmpty { sections.append((.today, today.sorted(by: comparator))) }
        if !yesterday.isEmpty { sections.append((.yesterday, yesterday.sorted(by: comparator))) }
        if !thisWeek.isEmpty { sections.append((.thisWeek, thisWeek.sorted(by: comparator))) }
        if !earlier.isEmpty { sections.append((.earlier, earlier.sorted(by: comparator))) }
        return sections
    }

    private func sortComparator(for order: HistorySortOrder) -> (SearchHistoryEntry, SearchHistoryEntry) -> Bool {
        switch order {
        case .newest:
            return { $0.lastViewedAt > $1.lastViewedAt }
        case .oldest:
            return { $0.lastViewedAt < $1.lastViewedAt }
        case .mostLookedUp:
            return { lhs, rhs in
                if lhs.lookupCount != rhs.lookupCount {
                    return lhs.lookupCount > rhs.lookupCount
                }
                return lhs.lastViewedAt > rhs.lastViewedAt
            }
        }
    }

    // MARK: - Legacy Migration

    @MainActor
    public func migrateLegacyQueriesIfNeeded(
        modelContext: ModelContext,
        database: DictionaryDatabase?,
        defaults: UserDefaults = .standard,
        forceCheckWhenEmpty: Bool = true
    ) async {
        await loadFromDiskAsync()

        let alreadyDone = defaults.bool(forKey: Self.legacyMigrationDoneKey)
        let shouldAttempt = !alreadyDone || (forceCheckWhenEmpty && entries.isEmpty)
        guard !hasAttemptedLegacyMigration, shouldAttempt else { return }
        hasAttemptedLegacyMigration = true
        defer {
            defaults.set(true, forKey: Self.legacyMigrationDoneKey)
        }

        let descriptor = FetchDescriptor<SearchHistoryItem>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        let legacyItems = (try? modelContext.fetch(descriptor)) ?? []
        Self.logger.info("Legacy SwiftData SearchHistoryItem check: found \(legacyItems.count) rows (current JSON entries: \(self.entries.count))")
        guard !legacyItems.isEmpty else { return }

        var uniqueItems: [(query: String, timestamp: Date)] = []
        var seen = Set<String>()
        for item in legacyItems {
            let cleaned = item.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            uniqueItems.append((cleaned, item.timestamp))
        }

        await migrateUniqueQueryPairs(uniqueItems, database: database)
    }

    public func migrateLegacyQueriesIfNeeded(_ queries: [String], database: DictionaryDatabase?) async {
        await loadFromDiskAsync()

        let alreadyDone = UserDefaults.standard.bool(forKey: Self.legacyMigrationDoneKey)
        let shouldAttempt = !alreadyDone || entries.isEmpty
        guard isDefaultStore, !hasAttemptedLegacyMigration, shouldAttempt else { return }
        hasAttemptedLegacyMigration = true
        defer {
            UserDefaults.standard.set(true, forKey: Self.legacyMigrationDoneKey)
        }

        var seen = Set<String>()
        let now = Date()
        let pairs: [(query: String, timestamp: Date)] = queries.enumerated().compactMap { idx, raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { return nil }
            return (cleaned, now.addingTimeInterval(-Double(idx) * 30.0))
        }
        await migrateUniqueQueryPairs(pairs, database: database)
    }

    private func migrateUniqueQueryPairs(
        _ items: [(query: String, timestamp: Date)],
        database: DictionaryDatabase?
    ) async {
        let batch = Array(items.prefix(Self.maxEntries))
        guard !batch.isEmpty else { return }

        let queries = batch.map(\.query)
        let previews = (try? await database?.fetchRichHistoryPreviews(for: queries)) ?? [:]

        var recoveredCount = 0
        // Iterate oldest -> newest so newest entries land at the top cleanly.
        for item in batch.reversed() {
            if let preview = previews[item.query], let selection = preview.selection {
                recordSelection(selection, at: item.timestamp)
                recoveredCount += 1
            } else {
                recordSubmittedQuery(item.query, resultCount: 1, at: item.timestamp)
                recoveredCount += 1
            }
        }
        Self.logger.info("Recovered \(recoveredCount) legacy SearchHistoryItem entries into SearchHistoryStore")
    }

    // MARK: - Persistence

    private func upsert(_ candidate: SearchHistoryEntry) {
        if let idx = entries.firstIndex(where: { $0.id == candidate.id }) {
            let existing = entries[idx]
            var updated = candidate
            updated.firstTrackedAt = existing.firstTrackedAt
            updated.lookupCount = existing.lookupCount + 1
            updated.isPinned = existing.isPinned
            entries[idx] = updated
        } else {
            entries.insert(candidate, at: 0)
        }
        sortAndTrim()
        scheduleSaveToDisk()
    }

    private func sortAndTrim() {
        entries.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.lastViewedAt > rhs.lastViewedAt
        }
        if entries.count > Self.maxEntries {
            var kept: [SearchHistoryEntry] = []
            kept.reserveCapacity(Self.maxEntries)
            let pinnedItems = entries.filter(\.isPinned)
            let unpinnedItems = entries.filter { !$0.isPinned }
            let remainingSlots = max(0, Self.maxEntries - pinnedItems.count)
            kept.append(contentsOf: pinnedItems.prefix(Self.maxEntries))
            kept.append(contentsOf: unpinnedItems.prefix(remainingSlots))
            entries = kept
        }
    }

    private func scheduleSaveToDisk() {
        if !isLoaded && entries.isEmpty {
            return
        }
        let snapshot = entries
        let actor = diskActor
        saveTask = Task {
            await actor.enqueueSave(snapshot)
        }
    }
}
