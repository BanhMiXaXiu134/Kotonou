import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("DictionaryDatabase Tests")
struct DictionaryDatabaseTests {
    private func openDB() throws -> DictionaryDatabase {
        try DictionaryDatabase.openBundled()
    }

    @Test("Vietnamese search without diacritics")
    func vietnameseNoDiacriticSearch() async throws {
        let db = try openDB()

        let results = try await db.searchVocab(query: "tieng nhat")
        #expect(results.contains(where: { $0.headword == "日本語" }))

        let japanResults = try await db.searchVocab(query: "nhật bản")
        #expect(japanResults.first?.headword == "日本")

        let schoolResults = try await db.searchVocab(query: "truong hoc")
        #expect(schoolResults.contains(where: { $0.headword == "学校" }))

        let kanjiHV = try await db.searchKanji(query: "hoc")
        #expect(kanjiHV.contains(where: { $0.literal == "学" && $0.hanViet == "HỌC" }))
    }

    @Test("Romaji-to-Kana live search")
    func romajiToKanaSearch() async throws {
        let db = try openDB()

        let gakkou = try await db.searchVocab(query: "gakkou")
        #expect(gakkou.contains(where: { $0.headword == "学校" }))

        let nihongo = try await db.searchVocab(query: "nihongo")
        #expect(nihongo.first?.headword == "日本語")

        let taberu = try await db.searchVocab(query: "taberu")
        #expect(taberu.first?.headword == "食べる")
    }

    @Test("Single character Kanji search in Vocabulary and Kanji")
    func singleCharKanjiSearch() async throws {
        let db = try openDB()

        let vocabResults = try await db.searchVocab(query: "学")
        #expect(!vocabResults.isEmpty)
        #expect(vocabResults.contains(where: { $0.headword.contains("学") }))

        let kanjiResults = try await db.searchKanji(query: "学")
        #expect(kanjiResults.first?.literal == "学")
    }

    @Test("Three-character CJK trigram substring search")
    func threeCharTrigramSearch() async throws {
        let db = try openDB()

        // Middle 3-char substring inside "一生懸命"
        let midSubstring = try await db.searchVocab(query: "生懸命")
        #expect(midSubstring.contains(where: { $0.headword == "一生懸命" }))

        // 3-char example sentence substring
        let exampleMatches = try await db.searchExamples(query: "勉強して")
        #expect(!exampleMatches.isEmpty)
    }

    @Test("Grammar search and entry detail relations")
    func grammarAndDetailRelations() async throws {
        let db = try openDB()

        let teiru = try await db.searchGrammar(query: "〜ている")
        #expect(teiru.contains(where: { $0.pattern.contains("ている") }))

        let grammarByVi = try await db.searchGrammar(query: "muon")
        #expect(grammarByVi.contains(where: { $0.pattern.contains("たい") }))

        let grammarByRomaji = try await db.searchGrammar(query: "teshimau")
        #expect(grammarByRomaji.contains(where: { $0.pattern.contains("てしまう") }))

        let compounds = try await db.fetchCompoundWords(forKanji: "学")
        #expect(!compounds.isEmpty)
        #expect(compounds.contains(where: { $0.headword.contains("学") }))

        if let taberu = try await db.searchVocab(query: "食べる", limit: 1).first {
            let vocabExamples = try await db.fetchExamples(forVocabID: taberu.id)
            #expect(!vocabExamples.isEmpty)
        }
    }

    @Test("Golden Hán-Việt compounds, Joyo Kanji, repetition mark 々, and JLPT N5")
    func goldenHanVietAndJLPTChecks() async throws {
        let db = try openDB()

        let goldenVocab: [(word: String, hanViet: String, jlpt: Int?)] = [
            ("委員会", "ỦY VIÊN HỘI", nil),
            ("委員長", "ỦY VIÊN TRƯỞNG", nil),
            ("意見", "Ý KIẾN", nil),
            ("違反", "VI PHẠM", nil),
            ("安全", "AN TOÀN", nil),
            ("日本", "NHẬT BẢN", 5),
            ("勉強", "MIỄN CƯỜNG", 5),
            ("会社", "HỘI XÃ", 5),
            ("社会", "XÃ HỘI", nil),
            ("生活", "SINH HOẠT", nil),
            ("経済", "KINH TẾ", nil),
            ("経験", "KINH NGHIỆM", nil),
            ("関係", "QUAN HỆ", nil),
            ("発表", "PHÁT BIỂU", nil),
            ("図書館", "ĐỒ THƯ QUÁN", 5),
            ("接続", "TIẾP TỤC", nil),
            ("人々", "NHÂN NHÂN", nil),
            ("時々", "THỜI THỜI", 5),
            ("音楽", "ÂM NHẠC", 5),
            ("銀行", "NGÂN HÀNG", 5),
            ("旅行", "LỮ HÀNH", 5),
        ]

        for item in goldenVocab {
            let rows = try await db.searchVocab(query: item.word, limit: 5)
            let match = rows.first(where: { $0.headword == item.word })
            #expect(match != nil, "Expected vocab \(item.word)")
            if let match {
                #expect(match.hanViet == item.hanViet, "\(item.word) Hán-Việt: got \(match.hanViet)")
                if let expectedJLPT = item.jlpt {
                    #expect(match.jlptLevel == expectedJLPT, "\(item.word) JLPT: got \(String(describing: match.jlptLevel))")
                }
            }
        }

        // Batch resolver handles 々 properly
        let resolved = try await db.fetchHanVietByHeadword(for: ["人々", "時々"])
        #expect(resolved["人々"] == "NHÂN NHÂN")
        #expect(resolved["時々"] == "THỜI THỜI")

        // Golden single Kanji & clean meaning_vi (zero leaked `[...]`)
        let goldenKanji: [(lit: String, hv: String, meaningSubstr: String?)] = [
            ("咲", "TIẾU", "cười"),
            ("愛", "ÁI", "yêu"),
            ("会", "HỘI", nil),
            ("長", "TRƯỞNG", nil),
            ("見", "KIẾN", nil),
            ("反", "PHẢN", nil),
        ]
        for k in goldenKanji {
            let rows = try await db.searchKanji(query: k.lit, limit: 3)
            let match = rows.first(where: { $0.literal == k.lit })
            #expect(match != nil, "Expected kanji \(k.lit)")
            if let match {
                #expect(match.hanViet == k.hv, "\(k.lit) HV: got \(match.hanViet)")
                #expect(!match.meaningVi.contains("["), "\(k.lit) leaked bracket: \(match.meaningVi)")
                if let sub = k.meaningSubstr {
                    #expect(match.meaningVi.lowercased().contains(sub))
                }
            }
        }
    }

    @Test("Hán-Việt search with diacritics, mixed tone styles, ASCII, and alternate readings")
    func hanVietSearchModes() async throws {
        let db = try openDB()

        for q in ["ủy viên hội", "uỷ viên hội", "uy vien hoi"] {
            let rows = try await db.searchVocab(query: q, limit: 10)
            #expect(rows.contains(where: { $0.headword == "委員会" }), "Query '\(q)' should match 委員会")
        }

        for q in ["ý kiến", "y kien"] {
            let rows = try await db.searchVocab(query: q, limit: 10)
            #expect(rows.first?.headword == "意見", "Query '\(q)' should rank 意見 first")
        }

        let nhatBan = try await db.searchVocab(query: "nhat ban", limit: 10)
        #expect(nhatBan.first?.headword == "日本")

        // Alternate Kanji readings remain searchable
        let altHoi = try await db.searchKanji(query: "cối", limit: 20)
        #expect(altHoi.contains(where: { $0.literal == "会" }))

        let altTruong = try await db.searchKanji(query: "tràng", limit: 20)
        #expect(altTruong.contains(where: { $0.literal == "長" }))

        // Daily study pack & JLPT browser queries return rich data
        let pack = try await db.fetchDailyStudyPack(jlptLevel: 5)
        #expect(pack.kanjiOfDay != nil)
        #expect(!pack.vocabItems.isEmpty)

        let n5Vocab = try await db.fetchVocab(jlptLevel: 5, limit: 20)
        #expect(n5Vocab.count == 20)
        #expect(n5Vocab.allSatisfy { $0.jlptLevel == 5 })
    }

    @Test("VietnameseNormalizer, RomajiConverter, and SVGPathParser")
    func normalizersAndSVGParser() {
        #expect(VietnameseNormalizer.normalize("Đất Nước Tiếng Nhật") == "dat nuoc tieng nhat")
        #expect(RomajiConverter.toHiragana("gakkou") == "がっこう")
        #expect(RomajiConverter.toHiragana("konnichiwa") == "こんにちわ")
        #expect(RomajiConverter.toHiragana("nihongo") == "にほんご")
        #expect(RomajiConverter.toHiragana("taberu") == "たべる")
        #expect(RomajiConverter.toHiragana("shinkansen") == "しんかんせん")
        #expect(RomajiConverter.toHiragana("shin'ya") == "しんや")
        #expect(RomajiConverter.toHiragana("matcha") == "まっちゃ")
        #expect(RomajiConverter.toHiragana("chishitsushakyo") == "ちしつしゃきょ")
        #expect(RomajiConverter.livePreviewPair("taberu")?.kana == "たべる")

        let path = SVGPathParser.parse("M 31.5,24.5 L 31.5,84.5")
        #expect(!path.isEmpty)
    }

    @Test("JLPT N5 and N4 return authentic beginner/elementary words with Vietnamese meanings and zero pollutants")
    func jlptN5AndN4ContainAuthenticVietnameseWords() async throws {
        let db = try openDB()
        let pollutants: Set<String> = ["〃", "仝", "蔕", "葵", "卿", "俥", "殺陣", "左党", "会談", "幹事", "機能"]

        let n5Top25 = try await db.fetchVocab(jlptLevel: 5, limit: 25)
        #expect(n5Top25.count == 25)
        for entry in n5Top25 {
            #expect(entry.jlptLevel == 5)
            #expect(!entry.isEnglishFallback, "N5 entry \(entry.headword) should have Vietnamese meaning, got \(entry.primaryGlossVi)")
            #expect(!entry.cleanPrimaryGlossVi.isEmpty)
            #expect(!pollutants.contains(entry.headword), "Unexpected N5 pollutant: \(entry.headword)")
        }

        let n4Top25 = try await db.fetchVocab(jlptLevel: 4, limit: 25)
        #expect(n4Top25.count == 25)
        for entry in n4Top25 {
            #expect(entry.jlptLevel == 4)
            #expect(!entry.isEnglishFallback, "N4 entry \(entry.headword) should have Vietnamese meaning, got \(entry.primaryGlossVi)")
            #expect(!entry.cleanPrimaryGlossVi.isEmpty)
        }
    }

    @Test("POSTagTranslator translates JMdict codes to Vietnamese and strips internal noise")
    func posTagTranslatorCoversJMdictCodesAndDropsNoise() {
        #expect(POSTagTranslator.translate("n") == "Danh từ")
        #expect(POSTagTranslator.translate("v5r") == "Động từ nhóm I (-ru)")
        #expect(POSTagTranslator.translate("v1") == "Động từ nhóm II (Ichidan)")
        #expect(POSTagTranslator.translate("adj-i") == "Tính từ đuôi -i")
        #expect(POSTagTranslator.translate("adj-na") == "Tính từ đuôi -na")
        #expect(POSTagTranslator.translate("Godan verb with 'ru' ending") == "Động từ nhóm I (-ru)")
        #expect(POSTagTranslator.translate("Ichidan verb") == "Động từ nhóm II (Ichidan)")
        #expect(POSTagTranslator.translate("expressions (phrases, clauses, etc.)") == "Thành ngữ / Cụm từ")
        #expect(POSTagTranslator.translate("1") == nil)
        #expect(POSTagTranslator.translate("2") == nil)
        #expect(POSTagTranslator.translate("MA") == nil)
    }

    @Test("JLPT Grammar browser and counts across N5-N1")
    func jlptGrammarBrowseAcrossLevels() async throws {
        let db = try openDB()
        for level in [5, 4, 3, 2, 1] {
            let counts = try await db.fetchJLPTCounts(jlptLevel: level)
            #expect(counts.vocab > 0, "Expected N\(level) vocab count > 0")
            #expect(counts.kanji > 0, "Expected N\(level) kanji count > 0")
            #expect(counts.grammar > 0, "Expected N\(level) grammar count > 0")

            let grammar = try await db.fetchGrammar(jlptLevel: level, limit: 20, offset: 0)
            #expect(!grammar.isEmpty, "Expected N\(level) grammar rows")
            #expect(grammar.allSatisfy { $0.jlptLevel == level })
        }
    }

    @Test("Hybrid Japanese SentenceTokenizerService segments full sentence with furigana")
    func sentenceTokenizerSegmentsWithFurigana() async throws {
        let db = try openDB()
        let tokenizer = SentenceTokenizerService(database: db)

        let sentence = "今日は友達と図書館で日本語を勉強します"
        let tokens = await tokenizer.tokenize(sentence)
        #expect(!tokens.isEmpty)

        let surfaces = tokens.map(\.surface)
        #expect(surfaces.contains("今日"))
        #expect(surfaces.contains("図書館"))
        #expect(surfaces.contains("日本語"))
        #expect(surfaces.contains("勉強"))

        if let toshokan = tokens.first(where: { $0.surface == "図書館" }) {
            #expect(toshokan.reading == "としょかん")
            #expect(toshokan.hanViet == "ĐỒ THƯ QUÁN")
            #expect(toshokan.vocabEntry != nil)
        }
        if let nihongo = tokens.first(where: { $0.surface == "日本語" }) {
            #expect(nihongo.reading == "にほんご")
        }

        // Batched lookup speed check on a full Japanese paragraph (< 100ms warm)
        let paragraph = "今日は友達と図書館で日本語を勉強します。明日も学校で先生と話します。"
        _ = await tokenizer.tokenize("事前準備")
        let clock = ContinuousClock()
        let t0 = clock.now
        let paraTokens = await tokenizer.tokenize(paragraph)
        let elapsed = t0.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        #expect(!paraTokens.isEmpty)
        #expect(ms < 100.0, "Tokenization took \(ms)ms (expected < 100ms)")
    }

    @MainActor
    @Test("SearchViewModel defaults to .all unified scope with Romaji and Kanji breakdown")
    func searchViewModelUnifiedAllAndRomaji() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 0)
        #expect(vm.selectedTab == .all)

        await vm.performUnifiedSearch(query: "taberu")
        #expect(vm.vocabResults.contains(where: { $0.headword == "食べる" }))

        await vm.performUnifiedSearch(query: "日本")
        #expect(vm.queryKanjiBreakdown.map(\.literal) == ["日", "本"])
        #expect(!vm.vocabResults.isEmpty)
    }

    @Test("JapaneseCharacterClassifier handles Kanji, Extension A, iteration mark 々, and Kana conversions")
    func characterClassifierCoverage() {
        #expect(JapaneseCharacterClassifier.containsKanji("食べる") == true)
        #expect(JapaneseCharacterClassifier.containsKanji("㐀") == true) // CJK Extension A (U+3400)
        #expect(JapaneseCharacterClassifier.isKanaOnly("ひらがな") == true)
        #expect(JapaneseCharacterClassifier.isKanaOnly("コーヒー") == true)
        #expect(JapaneseCharacterClassifier.isKanaOnly("日本") == false)
        #expect(JapaneseCharacterClassifier.extractOrderedKanjiSequence("人々") == ["人", "人"])
        #expect(JapaneseCharacterClassifier.extractUniqueKanjiLiterals("日々") == ["日"])
        #expect(JapaneseCharacterClassifier.katakanaToHiragana("カタカナ") == "かたかな")
    }

    @Test("fetchExamples(forVocab:limit:) returns richer ranked deduplicated examples")
    func enrichedVocabExamples() async throws {
        let db = try openDB()
        let taberu = try #require(try await db.searchVocab(query: "食べる", limit: 1).first)
        let taberuExamples = try await db.fetchExamples(forVocab: taberu, limit: 6)
        #expect(taberuExamples.count >= 4)
        #expect(Set(taberuExamples.map(\.jpText)).count == taberuExamples.count)

        let nihon = try #require(try await db.searchVocab(query: "日本", limit: 1).first)
        let nihonExamples = try await db.fetchExamples(forVocab: nihon, limit: 6)
        #expect(nihonExamples.count >= 4)
        #expect(Set(nihonExamples.map(\.id)).count == nihonExamples.count)
    }
}
