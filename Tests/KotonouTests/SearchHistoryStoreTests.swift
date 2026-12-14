import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("SearchHistoryStore Tests")
@MainActor
struct SearchHistoryStoreTests {
    private func makeIsolatedURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kotonou_history_test_\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("search_history_v2.json")
    }

    private func sampleVocab(id: Int64 = 101, headword: String = "食べる", reading: String = "たべる") -> VocabEntry {
        VocabEntry(
            id: id,
            headword: headword,
            reading: reading,
            furiganaJSON: "[]",
            altFormsJSON: "[]",
            romaji: "taberu",
            jlptLevel: 5,
            isCommon: true,
            frequencyRank: 42,
            posTagsJSON: "[\"v1\"]",
            primaryGlossVi: "ăn",
            meaningsVi: "ăn",
            meaningsViASCII: "an",
            hanViet: "THỰC",
            hanVietASCII: "thuc",
            sensesJSON: "[]"
        )
    }

    private func sampleKanji(id: Int64 = 202, literal: String = "日") -> KanjiEntry {
        KanjiEntry(
            id: id,
            literal: literal,
            hanViet: "NHẬT",
            onyomiJSON: "[\"ニチ\"]",
            kunyomiJSON: "[\"ひ\"]",
            meaningVi: "ngày, mặt trời",
            radicalChar: "日",
            strokeCount: 4,
            jlptLevel: 5,
            grade: 1,
            frequencyRank: 1,
            strokePathsJSON: "[]"
        )
    }

    private func sampleGrammar(id: Int64 = 303, pattern: String = "〜ている") -> GrammarEntry {
        GrammarEntry(
            id: id,
            pattern: pattern,
            patternKana: "ている",
            patternRomaji: "teiru",
            jlptLevel: 5,
            shortMeaningVi: "đang làm gì",
            explanationVi: "Diễn tả hành động đang diễn ra.",
            explanationViASCII: "Dien ta hanh dong dang dien ra.",
            formation: "Vて + いる",
            notesVi: ""
        )
    }

    @Test("Zero-result queries are rejected while valid queries are recorded")
    func rejectsZeroResultQueries() {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = SearchHistoryStore(storageURL: url)
        store.recordSubmittedQuery("あいい", resultCount: 0)
        #expect(store.entries.isEmpty)

        store.recordSubmittedQuery("   ", resultCount: 12)
        #expect(store.entries.isEmpty)

        store.recordSubmittedQuery("食べる", resultCount: 5)
        #expect(store.entries.count == 1)
        #expect(store.entries.first?.kind == .query)
        #expect(store.entries.first?.title == "食べる")
    }

    @Test("Repeated detail selection deduplicates, increments lookupCount, and preserves firstTrackedAt")
    func deduplicatesAndIncrementsCount() {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = SearchHistoryStore(storageURL: url)
        let vocab = sampleVocab()

        let calendar = Calendar.current
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 15))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 21, minute: 40))!

        store.recordSelection(.vocab(vocab), at: day1)
        #expect(store.entries.count == 1)
        #expect(store.entries.first?.lookupCount == 1)
        #expect(store.entries.first?.hanViet == "THỰC")
        #expect(store.entries.first?.firstTrackedAt == day1)
        #expect(store.entries.first?.lastViewedAt == day1)
        #expect(store.entries.first?.hasDistinctFirstTrackedDay == false)

        store.recordSelection(.vocab(vocab), at: day2)
        #expect(store.entries.count == 1)
        #expect(store.entries.first?.lookupCount == 2)
        #expect(store.entries.first?.firstTrackedAt == day1)
        #expect(store.entries.first?.lastViewedAt == day2)
        #expect(store.entries.first?.hasDistinctFirstTrackedDay == true)
        #expect(store.entries.first?.formattedFirstTrackedDate() == "10/12/2026")
        #expect(store.entries.first?.formattedTrackedDate(referenceDate: day2) == "Hôm nay · 21:40")

        let laterRef = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 8, minute: 0))!
        #expect(store.entries.first?.formattedTrackedDate(referenceDate: laterRef) == "14/12/2026")
    }

    @Test("Legacy JSON without firstTrackedAt decodes cleanly with firstTrackedAt equal to lastViewedAt")
    func decodesLegacyJSONWithoutFirstTrackedAt() throws {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let legacyJSON = """
        [
          {
            "id": "vocab:101",
            "kind": "vocab",
            "entryId": 101,
            "title": "食べる",
            "reading": "たべる",
            "hanViet": "THỰC",
            "meaning": "ăn",
            "jlptLevel": 5,
            "lastViewedAt": "2026-12-12T10:30:00Z",
            "lookupCount": 3,
            "isPinned": true
          }
        ]
        """
        try legacyJSON.data(using: .utf8)!.write(to: url, options: .atomic)

        let store = SearchHistoryStore(storageURL: url)
        #expect(store.entries.count == 1)
        let loaded = try #require(store.entries.first)
        #expect(loaded.firstTrackedAt == loaded.lastViewedAt)
        #expect(loaded.isPinned == true)
        #expect(loaded.lookupCount == 3)
        #expect(loaded.formattedFirstTrackedDate() == loaded.formattedTrackedDate(referenceDate: loaded.lastViewedAt.addingTimeInterval(86400 * 3)))
    }

    @Test("Pinning moves entries into .pinned section above date buckets")
    func pinningSortsToTopBucket() {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = SearchHistoryStore(storageURL: url)
        let now = Date()
        let earlier = now.addingTimeInterval(-3600)

        store.recordSelection(.vocab(sampleVocab()), at: earlier)
        store.recordSelection(.kanji(sampleKanji()), at: now)

        // Initially Kanji (more recent) is first inside .today
        #expect(store.entries.first?.id == "kanji:202")

        store.togglePin(id: "vocab:101")
        let sections = store.groupedSections(category: .all, now: now)
        #expect(sections.first?.bucket == .pinned)
        #expect(sections.first?.entries.first?.id == "vocab:101")
        #expect(sections.last?.bucket == .today)
        #expect(sections.last?.entries.first?.id == "kanji:202")
    }

    @Test("Category filter isolates vocab, kanji, and grammar entries")
    func categoryFiltering() {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = SearchHistoryStore(storageURL: url)
        store.recordSelection(.vocab(sampleVocab()))
        store.recordSelection(.kanji(sampleKanji()))
        store.recordSelection(.grammar(sampleGrammar()))
        store.recordSubmittedQuery("日本", resultCount: 8)

        #expect(store.filteredEntries(category: .all).count == 4)
        #expect(store.filteredEntries(category: .vocab).map(\.id) == ["vocab:101"])
        #expect(store.filteredEntries(category: .kanji).map(\.id) == ["kanji:202"])
        #expect(store.filteredEntries(category: .grammar).map(\.id) == ["grammar:303"])
    }

    @Test("Single-item delete removes only target entry and persists to disk")
    func singleDeletePersistsCleanly() {
        let url = makeIsolatedURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = SearchHistoryStore(storageURL: url)
        store.recordSelection(.vocab(sampleVocab()))
        store.recordSelection(.kanji(sampleKanji()))
        store.recordSelection(.grammar(sampleGrammar()))

        store.delete(id: "kanji:202")
        #expect(store.entries.count == 2)
        #expect(!store.entries.contains(where: { $0.id == "kanji:202" }))

        let reloaded = SearchHistoryStore(storageURL: url)
        #expect(reloaded.entries.count == 2)
        #expect(reloaded.entries.contains(where: { $0.id == "vocab:101" }))
        #expect(reloaded.entries.contains(where: { $0.id == "grammar:303" }))
    }
}
