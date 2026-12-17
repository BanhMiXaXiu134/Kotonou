import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("GrammarTranslationService Tests")
struct GrammarTranslationServiceTests {
    @Test("English grammar detection handles [EN], ASCII prose, and Vietnamese strings accurately")
    func englishDetection() {
        #expect(GrammarTranslationService.isPredominantlyEnglish("[EN] after (doing); after (an event)") == true)
        #expect(GrammarTranslationService.isPredominantlyEnglish("Indicates an obligation or necessity.") == true)
        #expect(GrammarTranslationService.isPredominantlyEnglish("Diễn tả nghĩa vụ, sự bắt buộc phải làm.") == false)
        #expect(GrammarTranslationService.isPredominantlyEnglish("〜てしまう") == false)
        #expect(GrammarTranslationService.isPredominantlyEnglish("") == false)
    }

    @MainActor
    @Test("Persistent JSON cache stores and reloads Vietnamese grammar translations offline")
    func persistentCacheRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KotonouGrammarTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheURL = tempDir.appendingPathComponent("translations_v1.json")
        let writer = GrammarTranslationService(cacheFileURL: cacheURL)

        let entry = GrammarEntry(
            id: 100,
            pattern: "あまり〜ない",
            patternKana: "あまりない",
            patternRomaji: "amarinai",
            jlptLevel: 5,
            shortMeaningVi: "[EN] not very; not much",
            explanationVi: "[EN] Always followed by a negative form.",
            explanationViASCII: "always followed by a negative form",
            formation: "あまり + V-ない / Adj-くない",
            notesVi: "[EN] Softens negative statements."
        )
        #expect(GrammarTranslationService.entryHasEnglishContent(entry) == true)
        #expect(writer.cachedTranslation(for: 100) == nil)
        #expect(writer.preferredShortMeaning(for: entry) == "not very; not much")

        let cached = CachedGrammarTranslation(
            shortMeaningVi: "không ... lắm",
            explanationVi: "Luôn đi kèm với thể phủ định ở cuối câu.",
            notesVi: "Giúp giảm nhẹ sắc thái phủ định.",
            exampleViByID: [7001: "Hôm nay trời không lạnh lắm."]
        )
        writer.storeTranslation(cached, for: 100)
        #expect(writer.preferredShortMeaning(for: entry) == "không ... lắm")

        // Reload fresh instance from disk -> hits 0ms offline cache
        let reader = GrammarTranslationService(cacheFileURL: cacheURL)
        let restored = try #require(reader.cachedTranslation(for: 100))
        #expect(restored.shortMeaningVi == "không ... lắm")
        #expect(restored.explanationVi == "Luôn đi kèm với thể phủ định ở cuối câu.")
        #expect(restored.notesVi == "Giúp giảm nhẹ sắc thái phủ định.")
        #expect(restored.exampleViByID[7001] == "Hôm nay trời không lạnh lắm.")
        #expect(reader.preferredShortMeaning(for: entry) == "không ... lắm")
    }

    @Test("CachedGrammarTranslation preserves formationVi and engineSource while decoding legacy v1 JSON")
    func fullFormationAndBackwardCompatibleDecode() throws {
        #expect(GrammarTranslationService.formationHasEnglishTokens("Verb-nai + なければならない") == true)
        #expect(GrammarTranslationService.formationHasEnglishTokens("V-て + しまう") == false)

        let legacyJSON = """
        {
          "shortMeaningVi": "lỡ làm",
          "explanationVi": "Diễn tả sự tiếc nuối.",
          "notesVi": "",
          "exampleViByID": [7001, "Ví dụ cũ"],
          "updatedAt": 0
        }
        """
        let decoded = try JSONDecoder().decode(CachedGrammarTranslation.self, from: Data(legacyJSON.utf8))
        #expect(decoded.shortMeaningVi == "lỡ làm")
        #expect(decoded.exampleViByID[7001] == "Ví dụ cũ")
        #expect(decoded.formationVi.isEmpty)
        #expect(decoded.engineSource == nil)
    }
}
