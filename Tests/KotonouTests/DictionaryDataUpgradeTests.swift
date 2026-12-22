import CoreText
import Foundation
import GRDB
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private struct StubConnectivity: NetworkConnectivityProviding {
    let connected: Bool
    func currentIsConnected() async -> Bool { connected }
}

private final class CountingGeminiClient: GeminiTranslating, @unchecked Sendable {
    var isConfigured: Bool = true
    var callCount = 0

    func translateSentence(text: String, direction: TranslateDirection, modelID: String) async throws -> SentenceTranslationResult {
        callCount += 1
        return SentenceTranslationResult(translatedText: "Gemini", naturalnessNote: nil, register: nil, source: .geminiFlash)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String) async throws -> CachedGrammarTranslation {
        callCount += 1
        return CachedGrammarTranslation(
            shortMeaningVi: "Gemini",
            explanationVi: "Gemini",
            notesVi: "",
            exampleViByID: [:],
            formationVi: entry.formation,
            engineSource: .geminiFlash
        )
    }

    func generateVocabExamples(entry: VocabEntry, count: Int, modelID: String) async throws -> [GeneratedVocabExample] {
        callCount += 1
        return []
    }

    func translateEnglishGloss(_ englishText: String, headword: String, modelID: String) async throws -> String {
        callCount += 1
        return "Gemini"
    }

    func translateExampleSentence(jpText: String, englishText: String, modelID: String) async throws -> String {
        callCount += 1
        return "Gemini"
    }

    func testConnection(modelID: String) async -> (isSuccess: Bool, message: String) {
        (true, "OK")
    }
}

private final class StubGoogleClient: GoogleTranslating, @unchecked Sendable {
    var callCount = 0

    func translate(text: String, source: String, target: String) async throws -> String {
        callCount += 1
        return "Google: \(text)"
    }

    func translateBatch(texts: [String], source: String, target: String) async throws -> [String] {
        callCount += 1
        return texts.map { "VI: \($0)" }
    }
}

private final class StubAppleFoundationClient: AppleFoundationTranslating, @unchecked Sendable {
    var isAvailable: Bool = false
    var unavailabilityReason: String? = "Unavailable in test"

    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        SentenceTranslationResult(translatedText: "Apple", naturalnessNote: nil, register: nil, source: .appleIntelligence)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        CachedGrammarTranslation(shortMeaningVi: "Apple", explanationVi: "Apple", notesVi: "", exampleViByID: [:], formationVi: entry.formation, engineSource: .appleIntelligence)
    }

    func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        "Apple: \(englishText)"
    }
}

@Suite("Dictionary v4 Data Upgrade & Offline/Online Contract Tests")
struct DictionaryDataUpgradeTests {
    private func openDB() throws -> DictionaryDatabase {
        try DictionaryDatabase.openBundled()
    }

    @Test("Schema v4, integrity_check == ok, and primary IDs remain intact")
    func schemaVersionIntegrityAndIDStability() async throws {
        let db = try openDB()
        let schemaVer = try await db.fetchSchemaVersion()
        #expect(schemaVer == 4)

        let integrity = try await db.runIntegrityCheck()
        #expect(integrity == "ok")

        let stats = try await db.fetchStats()
        #expect(stats.vocabCount == 219_491)
        #expect(stats.kanjiCount == 13_108)
        #expect(stats.grammarCount == 558)
        #expect(stats.examplesCount >= 85_500)

        // Core pre-existing IDs preserved
        let yado = try await db.fetchVocab(id: 1_337_190)
        #expect(yado?.headword == "宿")
        let g1 = try await db.fetchGrammar(id: 1)
        #expect(g1?.pattern == "〜てしまう")
        let g2 = try await db.fetchGrammar(id: 2)
        #expect(g2?.pattern == "〜なければならない")
    }

    @Test("All verbose verb POS tags normalized to compact codes and ConjugationEngine conjugates previously missed verbs")
    func verbNormalizationAndConjugation() async throws {
        let url = try #require(DictionaryDatabase.bundledDatabaseURL())
        let queue = try DatabaseQueue(path: url.path)

        let verboseOnlyCount = try await queue.read { db in
            try Int.fetchOne(
                db,
                sql: """
                SELECT COUNT(*) FROM vocab
                WHERE (pos_tags LIKE '%Ichidan verb%' OR pos_tags LIKE '%Godan verb%' OR pos_tags LIKE '%Kuru verb%')
                  AND pos_tags NOT LIKE '%"v1"%' AND pos_tags NOT LIKE '%"v1-s"%'
                  AND pos_tags NOT LIKE '%"v5%' AND pos_tags NOT LIKE '%"vk"%'
                """
            ) ?? -1
        }
        #expect(verboseOnlyCount == 0)

        // Belt-and-suspenders ConjugationEngine check with verbose strings
        let verboseForms = ConjugationEngine.conjugate(
            headword: "食べる",
            reading: "たべる",
            posTags: ["Ichidan verb", "transitive verb"]
        )
        #expect(verboseForms.count == 13)
        #expect(verboseForms.contains(where: { $0.surface == "食べます" }))

        let godanForms = ConjugationEngine.conjugate(
            headword: "書く",
            reading: "かく",
            posTags: ["Godan verb with 'ku' ending", "transitive verb"]
        )
        #expect(godanForms.count == 13)
        #expect(godanForms.contains(where: { $0.surface == "書いて" }))
    }

    @Test("Unfiltered variety preserved on 宿 (1337190), 宿 (2650170) patched, and 0 grammar entries have <3 examples")
    func unfilteredVarietyAndGrammarExampleCoverage() async throws {
        let db = try openDB()

        let yado = try #require(await db.fetchVocab(id: 1_337_190))
        let yadoExamples = try await db.fetchExamples(forVocab: yado, limit: 10)
        #expect(yadoExamples.count >= 3)
        #expect(yadoExamples.contains(where: { $0.jpText == "売春宿で働くつもりです。" }))

        let shuku = try #require(await db.fetchVocab(id: 2_650_170))
        #expect(!shuku.isEnglishFallback)
        let shukuExamples = try await db.fetchExamples(forVocab: shuku, limit: 10)
        #expect(!shukuExamples.isEmpty)

        // Previously 0-example grammar patterns now have >= 3 examples
        #expect(try await db.fetchExamples(forGrammarID: 1, limit: 10).count >= 3)
        #expect(try await db.fetchExamples(forGrammarID: 2, limit: 10).count >= 3)

        let url = try #require(DictionaryDatabase.bundledDatabaseURL())
        let queue = try DatabaseQueue(path: url.path)
        let underLinkedCount = try await queue.read { db in
            try Int.fetchOne(
                db,
                sql: """
                SELECT COUNT(*) FROM grammar g
                WHERE (SELECT COUNT(*) FROM grammar_example_links l WHERE l.grammar_id = g.id) < 3
                """
            ) ?? -1
        }
        #expect(underLinkedCount == 0)
    }

    @Test(">=95% examples have jp_reading, 100% grammar examples have jp_reading, and precomputed 売春宿 keeps 1 ruby run")
    func precomputedFuriganaAndAtomicRubyCompatibility() async throws {
        let url = try #require(DictionaryDatabase.bundledDatabaseURL())
        let queue = try DatabaseQueue(path: url.path)

        let stats = try await queue.read { db -> (total: Int, withReading: Int, grammarMissing: Int, brothelJSON: String) in
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM examples") ?? 0
            let withReading = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM examples WHERE jp_reading != ''") ?? 0
            let grammarMissing = try Int.fetchOne(
                db,
                sql: """
                SELECT COUNT(*) FROM grammar_example_links l
                JOIN examples e ON e.id = l.example_id
                WHERE e.jp_reading = ''
                """
            ) ?? -1
            let brothelJSON = try String.fetchOne(
                db,
                sql: "SELECT jp_furigana_json FROM examples WHERE jp_text = '売春宿で働くつもりです。' LIMIT 1"
            ) ?? "[]"
            return (total, withReading, grammarMissing, brothelJSON)
        }

        let ratio = Double(stats.withReading) / Double(max(1, stats.total))
        #expect(ratio >= 0.95)
        #expect(stats.grammarMissing == 0)

        let data = try #require(stats.brothelJSON.data(using: .utf8))
        let segments = try JSONDecoder().decode([FuriganaSegment].self, from: data)
        #expect(!segments.isEmpty)

        // Partial highlight on "宿" (UTF-16 range location 2, length 1) MUST keep 1 unbroken CTRubyAnnotation
        let built = CoreTextRubyBuilder.build(
            segments: segments,
            baseFontSize: 18,
            baseFontWeight: .medium,
            useMincho: false,
            textColor: .black,
            rubyColor: .darkGray,
            scalesWithDynamicType: false,
            spanColors: [(range: NSRange(location: 2, length: 1), foreground: .blue, background: nil, isUnderlined: true)]
        )
        var brothelRubyCount = 0
        built.attributedString.enumerateAttribute(
            CoreTextRubyBuilder.rubyAttributeKey,
            in: NSRange(location: 0, length: built.attributedString.length)
        ) { value, range, _ in
            guard let raw = value else { return }
            let ruby = raw as! CTRubyAnnotation
            if (CTRubyAnnotationGetTextForPosition(ruby, .before) as String?) == "ばいしゅんやど" {
                brothelRubyCount += 1
                #expect(range == NSRange(location: 0, length: 3))
            }
        }
        #expect(brothelRubyCount == 1)
        #expect(built.overlayHighlights.count == 1)
    }

    @Test(">=200 Vietnamese grammar entries, new additions (id > 625) decode nuance_vi & related_patterns, and offline cache reloads cleanly")
    func grammarRichnessAndOfflineCacheReload() async throws {
        let db = try openDB()
        let url = try #require(DictionaryDatabase.bundledDatabaseURL())
        let queue = try DatabaseQueue(path: url.path)

        let viGrammarCount = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM grammar WHERE short_meaning_vi NOT LIKE '[EN]%'") ?? 0
        }
        #expect(viGrammarCount >= 200)

        let newPattern = try #require(await db.fetchGrammar(id: 626))
        #expect(newPattern.pattern == "〜じゃん")
        #expect(!newPattern.nuanceVi.isEmpty)
        #expect(!newPattern.relatedPatterns.isEmpty)
        #expect(newPattern.registerDisplayLabel == "Khẩu ngữ")

        // Verify related pattern cross-lookup resolves cleanly
        let resolvedRelated = try await db.fetchGrammar(byPattern: "〜じゃないか")
        #expect(resolvedRelated != nil)

        // Verify cached GrammarNuanceAnalysis reloads offline without hitting Gemini
        let tempCacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotonou_m3_nuance_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempCacheURL) }

        let cache = TranslationCacheService(cacheFileURL: tempCacheURL)
        let saved = GrammarNuanceAnalysis(
            nuanceVi: "Dùng trong khẩu ngữ thân mật để nhấn mạnh điều hiển nhiên.",
            comparisonVi: "Mềm hơn 〜じゃないか.",
            source: .cache
        )
        await cache.set(saved, source: .cache, for: .grammarNuance(grammarID: newPattern.id), immediate: true)

        let reloadedCache = TranslationCacheService(cacheFileURL: tempCacheURL)
        let hit = await reloadedCache.get(GrammarNuanceAnalysis.self, for: .grammarNuance(grammarID: newPattern.id))
        #expect(hit?.value.nuanceVi == saved.nuanceVi)

        // Verify offline nuance reload + automatic grammar localization with allowGemini: false perform 0 Gemini calls
        let gemini = CountingGeminiClient()
        let google = StubGoogleClient()
        let apple = StubAppleFoundationClient()

        let offlineRouter = TranslationRouter(
            cache: reloadedCache,
            gemini: gemini,
            google: google,
            appleFoundation: apple,
            reachability: StubConnectivity(connected: false)
        )
        let cachedNuance = await offlineRouter.cachedGrammarNuance(grammarID: newPattern.id)
        #expect(cachedNuance?.nuanceVi == saved.nuanceVi)
        #expect(gemini.callCount == 0)

        let onlineRouter = TranslationRouter(
            cache: reloadedCache,
            gemini: gemini,
            google: google,
            appleFoundation: apple,
            reachability: StubConnectivity(connected: true)
        )
        let enOnlyGrammarID = try #require(await queue.read { db in
            try Int64.fetchOne(db, sql: "SELECT id FROM grammar WHERE short_meaning_vi LIKE '[EN]%' LIMIT 1")
        })
        let enOnlyPattern = try #require(await db.fetchGrammar(id: enOnlyGrammarID))
        let localizedOutcome = await onlineRouter.translateGrammarFull(
            entry: enOnlyPattern,
            examples: [],
            preference: .auto,
            allowGemini: false
        )
        guard case .resolved(_, let locSource) = localizedOutcome else {
            Issue.record("Expected free Google localization when allowGemini is false")
            return
        }
        #expect(locSource == .googleOnline)
        #expect(google.callCount >= 1)
        #expect(gemini.callCount == 0)

        // Reloading the localized grammar entry offline hits cache with 0 Gemini calls
        let offlineGrammarOutcome = await offlineRouter.translateGrammarFull(
            entry: enOnlyPattern,
            examples: [],
            preference: .auto,
            allowGemini: false
        )
        guard case .resolved(_, let offlineSource) = offlineGrammarOutcome else {
            Issue.record("Expected offline cache hit for localized grammar")
            return
        }
        #expect(offlineSource == .cache)
        #expect(gemini.callCount == 0)
    }
}
