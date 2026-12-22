import CoreText
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("FuriganaSegmenter & CoreText Ruby Tests", .serialized)
struct FuriganaSegmenterTests {
    @Test("Okurigana splits strictly over Kanji runs for verbs, adjectives, and compound affixes")
    func okuriganaSplitting() {
        #expect(
            FuriganaSegmenter.segment(surface: "食べる", reading: "たべる") == [
                FuriganaSegment(text: "食", reading: "た"),
                FuriganaSegment(text: "べる", reading: nil)
            ]
        )

        #expect(
            FuriganaSegmenter.segment(surface: "新しい", reading: "あたらしい") == [
                FuriganaSegment(text: "新", reading: "あたら"),
                FuriganaSegment(text: "しい", reading: nil)
            ]
        )

        #expect(
            FuriganaSegmenter.segment(surface: "申し込み", reading: "もうしこみ") == [
                FuriganaSegment(text: "申", reading: "もう"),
                FuriganaSegment(text: "し", reading: nil),
                FuriganaSegment(text: "込", reading: "こ"),
                FuriganaSegment(text: "み", reading: nil)
            ]
        )

        #expect(
            FuriganaSegmenter.segment(surface: "思い出", reading: "おもいで") == [
                FuriganaSegment(text: "思", reading: "おも"),
                FuriganaSegment(text: "い", reading: nil),
                FuriganaSegment(text: "出", reading: "で")
            ]
        )
    }

    @Test("Irregular compounds keep ruby reading cleanly across the full compound")
    func irregularCompounds() {
        #expect(
            FuriganaSegmenter.segment(surface: "今日", reading: "きょう") == [
                FuriganaSegment(text: "今日", reading: "きょう")
            ]
        )
        #expect(
            FuriganaSegmenter.segment(surface: "大人", reading: "おとな") == [
                FuriganaSegment(text: "大人", reading: "おとな")
            ]
        )
        #expect(
            FuriganaSegmenter.segment(surface: "一人", reading: "ひとり") == [
                FuriganaSegment(text: "一人", reading: "ひとり")
            ]
        )
    }

    @Test("Kana-only words, mixed punctuation, and coarse segment normalization work cleanly")
    func kanaPunctuationAndNormalization() {
        #expect(
            FuriganaSegmenter.segment(surface: "ありがとう", reading: "ありがとう") == [
                FuriganaSegment(text: "ありがとう", reading: nil)
            ]
        )

        #expect(
            FuriganaSegmenter.segment(surface: "「食べる」", reading: "たべる") == [
                FuriganaSegment(text: "「", reading: nil),
                FuriganaSegment(text: "食", reading: "た"),
                FuriganaSegment(text: "べる」", reading: nil)
            ]
        )

        let coarse = [FuriganaSegment(text: "お父さん", reading: "おとうさん")]
        #expect(
            FuriganaSegmenter.normalizedSegments(coarse, fallbackSurface: "お父さん") == [
                FuriganaSegment(text: "お", reading: nil),
                FuriganaSegment(text: "父", reading: "とう"),
                FuriganaSegment(text: "さん", reading: nil)
            ]
        )
    }

    @Test("Bounded memoization cache hits on repeat segmentation")
    func memoizationCache() {
        FuriganaSegmenter.clearCache()
        #expect(FuriganaSegmenter.cacheCount == 0)

        let first = FuriganaSegmenter.segment(surface: "申し込み", reading: "もうしこみ")
        #expect(FuriganaSegmenter.cacheCount == 1)

        let second = FuriganaSegmenter.segment(surface: "申し込み", reading: "もうしこみ")
        #expect(FuriganaSegmenter.cacheCount == 1)
        #expect(first == second)

        _ = FuriganaSegmenter.segment(surface: "優しい", reading: "やさしい")
        #expect(FuriganaSegmenter.cacheCount == 2)
    }

    @Test("CoreTextRubyBuilder attaches CTRubyAnnotation strictly to Kanji runs and never plain kana")
    func coreTextRubyAttachesOnlyToKanjiRuns() {
        var sentenceSegments: [FuriganaSegment] = []
        sentenceSegments.append(contentsOf: FuriganaSegmenter.segment(surface: "彼女", reading: "かのじょ"))
        sentenceSegments.append(FuriganaSegment(text: "はいつも", reading: nil))
        sentenceSegments.append(contentsOf: FuriganaSegmenter.segment(surface: "優しい", reading: "やさしい"))
        sentenceSegments.append(contentsOf: FuriganaSegmenter.segment(surface: "言葉", reading: "ことば"))
        sentenceSegments.append(FuriganaSegment(text: "を", reading: nil))
        sentenceSegments.append(contentsOf: FuriganaSegmenter.segment(surface: "使って", reading: "つかって"))
        sentenceSegments.append(contentsOf: FuriganaSegmenter.segment(surface: "話します。", reading: "はなします。"))

        let attributed = CoreTextRubyBuilder.buildAttributedString(
            segments: sentenceSegments,
            baseFontSize: 18,
            baseFontWeight: .medium,
            useMincho: false,
            textColor: .black,
            rubyColor: .darkGray,
            scalesWithDynamicType: false
        )

        #expect(attributed.string == "彼女はいつも優しい言葉を使って話します。")

        let ns = attributed.string as NSString
        var rubyRuns: [(surface: String, rubyText: String)] = []
        var plainRuns: [String] = []

        attributed.enumerateAttribute(
            CoreTextRubyBuilder.rubyAttributeKey,
            in: NSRange(location: 0, length: attributed.length),
            options: []
        ) { value, range, _ in
            let sub = ns.substring(with: range)
            if let value {
                let ruby = value as! CTRubyAnnotation
                let reading = (CTRubyAnnotationGetTextForPosition(ruby, .before) as String?) ?? ""
                rubyRuns.append((sub, reading))
            } else {
                plainRuns.append(sub)
            }
        }

        #expect(rubyRuns.map(\.surface) == ["彼女", "優", "言葉", "使", "話"])
        #expect(rubyRuns.map(\.rubyText) == ["かのじょ", "やさ", "ことば", "つか", "はな"])
        #expect(plainRuns == ["はいつも", "しい", "を", "って", "します。"])
    }

    @Test("Offline morphological reading fallback resolves common Kanji without DB")
    func offlineHiraganaFallbackForKanji() {
        #expect(SentenceTokenizerService.offlineHiraganaReading(for: "食べる") == "たべる")
        #expect(SentenceTokenizerService.offlineHiraganaReading(for: "食べない") == "たべない")
        #expect(SentenceTokenizerService.offlineHiraganaReading(for: "学生") == "がくせい")
        let nihongo = SentenceTokenizerService.offlineHiraganaReading(for: "日本語")
        #expect(nihongo == "にほんご" || nihongo == "にっぽんご")
        #expect(SentenceTokenizerService.offlineHiraganaReading(for: "嫌い") == "きらい")
    }

    @Test("UTF-16 highlightRanges matches occurrences consistently regardless of furigana state")
    func utf16HighlightRangesExact() {
        let sentence = "毎日日本語を勉強しています。日本語が楽しい。"
        let ranges = InteractiveJapaneseText.highlightRanges(in: sentence, needle: "日本語")
        #expect(ranges.count == 2)
        let ns = sentence as NSString
        #expect(ns.substring(with: ranges[0]) == "日本語")
        #expect(ns.substring(with: ranges[1]) == "日本語")
        #expect(InteractiveJapaneseText.highlightRanges(in: sentence, needle: "").isEmpty)
        #expect(InteractiveJapaneseText.highlightRanges(in: sentence, needle: nil).isEmpty)
    }

    @Test("CoreTextRubyBuilder hitTestUTF16Index handles wrapped lines with top-down Y-flip")
    func wrappedHitTestingMath() {
        let segments = [
            FuriganaSegment(text: "日本", reading: "にほん"),
            FuriganaSegment(text: "の", reading: nil),
            FuriganaSegment(text: "文化", reading: "ぶんか"),
            FuriganaSegment(text: "と", reading: nil),
            FuriganaSegment(text: "言語", reading: "げんご"),
            FuriganaSegment(text: "を", reading: nil),
            FuriganaSegment(text: "学びます", reading: "まなびます")
        ]
        let attr = CoreTextRubyBuilder.buildAttributedString(
            segments: segments,
            baseFontSize: 18,
            baseFontWeight: .medium,
            useMincho: false,
            textColor: .black,
            rubyColor: .darkGray,
            scalesWithDynamicType: false
        )
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        // Narrow width forces multiple wrapped lines
        let measured = CoreTextRubyBuilder.measureSize(framesetter: framesetter, proposedWidth: 110, topInset: 10)
        let bounds = CGRect(origin: .zero, size: measured)

        // Top line leftmost character (~index 0 or 1)
        let topHit = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: CGPoint(x: 12, y: 18),
            inBounds: bounds,
            topInset: 10,
            framesetter: framesetter
        )
        // Middle line hit
        let midHit = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: CGPoint(x: 12, y: measured.height * 0.50),
            inBounds: bounds,
            topInset: 10,
            framesetter: framesetter
        )
        // Lower line leftmost character (within final wrapped line bounds)
        let bottomHit = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: CGPoint(x: 10, y: measured.height - 16),
            inBounds: bounds,
            topInset: 10,
            framesetter: framesetter
        )
        // Tapping empty trailing whitespace past the short wrapped final line must NOT snap to text
        let trailingBlankHit = CoreTextRubyBuilder.hitTestUTF16Index(
            atTopDownPoint: CGPoint(x: 92, y: measured.height - 16),
            inBounds: bounds,
            topInset: 10,
            framesetter: framesetter
        )
        #expect(topHit != nil)
        #expect(midHit != nil)
        #expect(bottomHit != nil)
        #expect(trailingBlankHit == nil)
        if let topHit, let midHit, let bottomHit {
            #expect(topHit < 4)
            #expect(midHit > topHit)
            #expect(bottomHit > midHit)
        }
    }

    @Test("Partial highlight on 売春宿 (宿) keeps single unbroken CTRubyAnnotation and isolates で from 働く")
    func partialHighlightPreventsRubyRunSplitting() async throws {
        let segments: [FuriganaSegment] = [
            FuriganaSegment(text: "売春宿", reading: "ばいしゅんやど"),
            FuriganaSegment(text: "で", reading: nil),
            FuriganaSegment(text: "働", reading: "はたら"),
            FuriganaSegment(text: "くつもりです。", reading: nil)
        ]
        // Highlight "宿" (UTF-16 range location 2, length 1 inside "売春宿")
        let hlRange = NSRange(location: 2, length: 1)
        let built = CoreTextRubyBuilder.build(
            segments: segments,
            baseFontSize: 18,
            baseFontWeight: .medium,
            useMincho: false,
            textColor: .black,
            rubyColor: .darkGray,
            scalesWithDynamicType: false,
            spanColors: [(range: hlRange, foreground: .blue, background: nil, isUnderlined: true)]
        )

        var rubyRuns: [(range: NSRange, reading: String)] = []
        built.attributedString.enumerateAttribute(
            CoreTextRubyBuilder.rubyAttributeKey,
            in: NSRange(location: 0, length: built.attributedString.length)
        ) { value, range, _ in
            guard let raw = value else { return }
            let ruby = raw as! CTRubyAnnotation
            let text = CTRubyAnnotationGetTextForPosition(ruby, .before) as String? ?? ""
            rubyRuns.append((range: range, reading: text))
        }

        // Exactly ONE ruby annotation for "ばいしゅんやど" spanning all 3 characters of "売春宿"
        let brothelRuns = rubyRuns.filter { $0.reading == "ばいしゅんやど" }
        #expect(brothelRuns.count == 1)
        #expect(brothelRuns.first?.range == NSRange(location: 0, length: 3))

        // Partial highlight MUST be routed to overlayHighlights rather than splitting the attribute run
        #expect(built.overlayHighlights.count == 1)
        #expect(built.overlayHighlights.first?.utf16Range == hlRange)
        #expect(built.overlayHighlights.first?.isUnderlined == true)

        // Confirm "で" is NOT merged into "働"'s ruby when tokenizing the sentence
        let db = try DictionaryDatabase.openBundled()
        let tokenizer = SentenceTokenizerService(database: db)
        let tokens = await tokenizer.tokenize("売春宿で働くつもりです。")
        let deToken = tokens.first { $0.surface == "で" }
        let hatarakuToken = tokens.first { $0.surface.contains("働") }
        #expect(deToken != nil)
        #expect(hatarakuToken != nil)
        #expect(hatarakuToken?.surface.hasPrefix("で") == false)
    }

    @Test("Partial highlight on jukujikun 今日 (今 or 日) keeps single きょう CTRubyAnnotation run")
    func partialHighlightOnJukujikunKeepsSingleRubyRun() {
        let segments = [
            FuriganaSegment(text: "今日", reading: "きょう"),
            FuriganaSegment(text: "は良い日。", reading: nil)
        ]
        for subLoc in [0, 1] {
            let hlRange = NSRange(location: subLoc, length: 1)
            let built = CoreTextRubyBuilder.build(
                segments: segments,
                baseFontSize: 18,
                baseFontWeight: .medium,
                useMincho: false,
                textColor: .black,
                rubyColor: .darkGray,
                scalesWithDynamicType: false,
                spanColors: [(range: hlRange, foreground: .blue, background: nil, isUnderlined: true)]
            )

            var kyoRuns: [NSRange] = []
            built.attributedString.enumerateAttribute(
                CoreTextRubyBuilder.rubyAttributeKey,
                in: NSRange(location: 0, length: built.attributedString.length)
            ) { value, range, _ in
                guard let raw = value else { return }
                let ruby = raw as! CTRubyAnnotation
                if (CTRubyAnnotationGetTextForPosition(ruby, .before) as String?) == "きょう" {
                    kyoRuns.append(range)
                }
            }
            #expect(kyoRuns.count == 1)
            #expect(kyoRuns.first == NSRange(location: 0, length: 2))
            #expect(built.overlayHighlights.count == 1)
            #expect(built.overlayHighlights.first?.utf16Range == hlRange)
        }
    }
}
