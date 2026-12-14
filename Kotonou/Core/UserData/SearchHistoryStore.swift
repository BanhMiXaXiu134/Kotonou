import Foundation
import Observation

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

    public var id: String { rawValue }
}

public enum HistoryDateBucket: String, CaseIterable, Identifiable, Sendable {
    case pinned = "Đã ghim"
    case today = "Hôm nay"
    case yesterday = "Hôm qua"
    case earlier = "Trước đó"

    public var id: String { rawValue }
}

/// Persistent categorized search & lookup history store backed by
/// `Application Support/Kotonou_History/search_history_v2.json`.
@MainActor
@Observable
public final class SearchHistoryStore {
    public static let maxEntries: Int = 100
    private static let legacyMigrationDoneKey = "kotonou_history_v2_migrated"

    public private(set) var entries: [SearchHistoryEntry] = []

    private let storageURL: URL
    private let isDefaultStore: Bool
    private var hasAttemptedLegacyMigration = false

    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Kotonou_History", isDirectory: true)
            .appendingPathComponent("search_history_v2.json")
    }

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
            self.isDefaultStore = false
        } else {
            self.storageURL = Self.defaultStorageURL
            self.isDefaultStore = true
        }
        loadFromDisk()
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
        saveToDisk()
    }

    public func delete(id: String) {
        let before = entries.count
        entries.removeAll { $0.id == id }
        guard entries.count != before else { return }
        saveToDisk()
    }

    public func clearAll() {
        entries.removeAll()
        saveToDisk()
    }

    // MARK: - Queries & Grouping

    public func filteredEntries(category: HistoryCategoryFilter) -> [SearchHistoryEntry] {
        switch category {
        case .all:
            return entries
        case .vocab:
            return entries.filter { $0.kind == .vocab }
        case .kanji:
            return entries.filter { $0.kind == .kanji }
        case .grammar:
            return entries.filter { $0.kind == .grammar }
        }
    }

    public func groupedSections(
        category: HistoryCategoryFilter,
        now: Date = Date()
    ) -> [(bucket: HistoryDateBucket, entries: [SearchHistoryEntry])] {
        let filtered = filteredEntries(category: category)
        guard !filtered.isEmpty else { return [] }

        var pinned: [SearchHistoryEntry] = []
        var today: [SearchHistoryEntry] = []
        var yesterday: [SearchHistoryEntry] = []
        var earlier: [SearchHistoryEntry] = []

        let calendar = Calendar.current
        let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now)

        for item in filtered {
            if item.isPinned {
                pinned.append(item)
            } else if calendar.isDate(item.lastViewedAt, inSameDayAs: now) {
                today.append(item)
            } else if let yDate = yesterdayDate, calendar.isDate(item.lastViewedAt, inSameDayAs: yDate) {
                yesterday.append(item)
            } else {
                earlier.append(item)
            }
        }

        let byRecency: (SearchHistoryEntry, SearchHistoryEntry) -> Bool = { $0.lastViewedAt > $1.lastViewedAt }
        var sections: [(bucket: HistoryDateBucket, entries: [SearchHistoryEntry])] = []
        if !pinned.isEmpty { sections.append((.pinned, pinned.sorted(by: byRecency))) }
        if !today.isEmpty { sections.append((.today, today.sorted(by: byRecency))) }
        if !yesterday.isEmpty { sections.append((.yesterday, yesterday.sorted(by: byRecency))) }
        if !earlier.isEmpty { sections.append((.earlier, earlier.sorted(by: byRecency))) }
        return sections
    }

    // MARK: - Legacy Migration

    public func migrateLegacyQueriesIfNeeded(_ queries: [String], database: DictionaryDatabase?) async {
        guard isDefaultStore, !hasAttemptedLegacyMigration else { return }
        hasAttemptedLegacyMigration = true
        guard !UserDefaults.standard.bool(forKey: Self.legacyMigrationDoneKey) else { return }
        defer {
            UserDefaults.standard.set(true, forKey: Self.legacyMigrationDoneKey)
        }

        let cleaned = Array(Set(queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
        guard !cleaned.isEmpty, let database else { return }

        if let previews = try? await database.fetchRichHistoryPreviews(for: Array(cleaned.prefix(40))) {
            let now = Date()
            for (idx, q) in cleaned.prefix(40).enumerated() {
                guard let preview = previews[q], let selection = preview.selection else { continue }
                let stamped = now.addingTimeInterval(-Double(idx) * 30.0)
                recordSelection(selection, at: stamped)
            }
        }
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
        saveToDisk()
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

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([SearchHistoryEntry].self, from: data) {
            entries = decoded
            sortAndTrim()
        }
    }

    private func saveToDisk() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
