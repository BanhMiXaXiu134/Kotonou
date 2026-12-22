import CoreFoundation
import Foundation

public enum SentenceTokenCategory: String, CaseIterable, Hashable, Sendable {
    case noun
    case verb
    case adjective
    case particle
    case expression
    case punctuation
    case other

    public var labelVi: String {
        switch self {
        case .noun: return "Danh từ"
        case .verb: return "Động từ"
        case .adjective: return "Tính từ"
        case .particle: return "Trợ từ"
        case .expression: return "Thành ngữ"
        case .punctuation: return "Dấu câu"
        case .other: return "Khác"
        }
    }
}

public struct AnalyzedSentenceToken: Identifiable, Hashable, Sendable {
    public let id: Int
    public let surface: String
    public let reading: String
    public let hanViet: String
    public let shortGlossVi: String
    public let category: SentenceTokenCategory
    public let vocabEntry: VocabEntry?

    public var hasKanji: Bool {
        JapaneseCharacterClassifier.containsKanji(surface)
    }

    public var isLookupEligible: Bool {
        category != .punctuation && !surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var furiganaSegments: [FuriganaSegment] {
        FuriganaSegmenter.segment(surface: surface, reading: reading)
    }
}

private final class VocabFormCacheBox: NSObject {
    let entry: VocabEntry?
    init(_ entry: VocabEntry?) {
        self.entry = entry
    }
}

private final class SentenceResultCacheBox: NSObject {
    let tokens: [AnalyzedSentenceToken]
    init(_ tokens: [AnalyzedSentenceToken]) {
        self.tokens = tokens
    }
}

/// Hybrid Japanese Sentence Tokenizer combining Longest-Match `dictionary.sqlite` lookup
/// with Apple's `CFStringTokenizer` morphological segmentation (`ja-JP`), off-main-thread execution,
/// pruned candidate sets, and bounded in-memory caching.
public final class SentenceTokenizerService: @unchecked Sendable {
    private let database: DictionaryDatabase?
    private let formCache: NSCache<NSString, VocabFormCacheBox> = {
        let cache = NSCache<NSString, VocabFormCacheBox>()
        cache.countLimit = 4000
        return cache
    }()
    private let sentenceCache: NSCache<NSString, SentenceResultCacheBox> = {
        let cache = NSCache<NSString, SentenceResultCacheBox>()
        cache.countLimit = 256
        return cache
    }()

    private static let commonParticles: Set<String> = [
        "は", "が", "を", "に", "へ", "で", "と", "から", "まで", "より", "の",
        "も", "や", "か", "ね", "よ", "わ", "な", "さ", "ば", "て", "って",
        "けど", "けれど", "ので", "のに", "ながら", "たり", "しか", "だけ", "ばかり"
    ]

    private static let isolatedLeadingParticles: Set<String> = [
        "で", "を", "が", "に", "は", "の", "と", "も"
    ]

    private static let commonCopulaOrAux: [String: (reading: String, gloss: String, cat: SentenceTokenCategory)] = [
        "ます": ("ます", "trợ động từ lịch sự", .verb),
        "ました": ("ました", "đã (quá khứ lịch sự)", .verb),
        "ません": ("ません", "không (phủ định lịch sự)", .verb),
        "です": ("です", "là (lịch sự)", .expression),
        "でした": ("でした", "đã là (lịch sự)", .expression),
        "だ": ("だ", "là (thể thông thường)", .expression),
        "ている": ("ている", "đang làm / trạng thái tiếp diễn", .verb),
        "ています": ("ています", "đang làm / trạng thái tiếp diễn", .verb),
        "ない": ("ない", "không (phủ định)", .adjective),
        "たい": ("たい", "muốn (làm gì)", .adjective),
        "する": ("する", "làm", .verb),
        "します": ("します", "làm (lịch sự)", .verb),
        "した": ("した", "đã làm", .verb),
    ]

    public init(database: DictionaryDatabase?) {
        self.database = database
    }

    public func tokenize(_ rawText: String) async -> [AnalyzedSentenceToken] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let cachedSentence = sentenceCache.object(forKey: trimmed as NSString)?.tokens {
            return cachedSentence
        }

        // Run CFStringTokenizer segmentation and candidate pruning strictly off @MainActor
        let prep = await Task.detached(priority: .userInitiated) { [formCache] in
            let chars = Array(trimmed)
            let n = chars.count
            let appleSegments = Self.cfStringSegments(trimmed)

            var candidateSet = Set<String>()
            candidateSet.reserveCapacity(n * 3)

            for seg in appleSegments where !seg.text.isEmpty {
                if !Self.containsBoundaryNoise(seg.text) {
                    candidateSet.insert(seg.text)
                }
            }

            let maxWindow = min(8, n)
            for i in 0..<n {
                let firstChar = chars[i]
                if firstChar.isWhitespace || firstChar.isNewline || Self.isPunctuationChar(firstChar) {
                    continue
                }
                if Self.containsKanji(String(firstChar)) {
                    candidateSet.insert(String(firstChar))
                }
                if maxWindow >= 2 {
                    let startsWithIsolatedParticle = Self.isolatedLeadingParticles.contains(String(firstChar))
                    for len in 2...maxWindow where i + len <= n {
                        if startsWithIsolatedParticle && Self.containsKanji(String(chars[i + 1])) {
                            break
                        }
                        let sub = String(chars[i..<(i + len)])
                        if Self.containsBoundaryNoise(sub) {
                            break
                        }
                        if Self.containsKanji(sub) {
                            candidateSet.insert(sub)
                        }
                    }
                }
            }

            var cachedVocab: [String: VocabEntry] = [:]
            var missingCandidates: [String] = []
            missingCandidates.reserveCapacity(candidateSet.count)

            for form in candidateSet {
                if let boxed = formCache.object(forKey: form as NSString) {
                    if let hit = boxed.entry {
                        cachedVocab[form] = hit
                    }
                } else {
                    missingCandidates.append(form)
                }
            }

            return (chars, appleSegments, cachedVocab, missingCandidates)
        }.value

        try? Task.checkCancellation()

        var vocabMap = prep.2
        if let database, !prep.3.isEmpty {
            let fetched = (try? await database.fetchVocabByExactForms(prep.3)) ?? [:]
            for form in prep.3 {
                let hit = fetched[form]
                formCache.setObject(VocabFormCacheBox(hit), forKey: form as NSString)
                if let hit {
                    vocabMap[form] = hit
                }
            }
        }

        try? Task.checkCancellation()

        let chars = prep.0
        let appleSegments = prep.1
        let output = await Task.detached(priority: .userInitiated) {
            Self.assembleTokens(chars: chars, appleSegments: appleSegments, vocabMap: vocabMap)
        }.value

        if !Task.isCancelled {
            sentenceCache.setObject(SentenceResultCacheBox(output), forKey: trimmed as NSString)
        }
        return output
    }

    // MARK: - Helpers

    private static func assembleTokens(
        chars: [Character],
        appleSegments: [(start: Int, len: Int, text: String)],
        vocabMap: [String: VocabEntry]
    ) -> [AnalyzedSentenceToken] {
        let n = chars.count
        var appleStartMap: [Int: (len: Int, text: String)] = [:]
        appleStartMap.reserveCapacity(appleSegments.count)
        for seg in appleSegments {
            appleStartMap[seg.start] = (seg.len, seg.text)
        }

        var output: [AnalyzedSentenceToken] = []
        output.reserveCapacity(appleSegments.count + 4)
        var idx = 0
        var nextID = 0

        while idx < n {
            let ch = chars[idx]
            if ch.isWhitespace || ch.isNewline {
                idx += 1
                continue
            }

            if isPunctuationChar(ch) {
                output.append(AnalyzedSentenceToken(
                    id: nextID,
                    surface: String(ch),
                    reading: "",
                    hanViet: "",
                    shortGlossVi: "",
                    category: .punctuation,
                    vocabEntry: nil
                ))
                nextID += 1
                idx += 1
                continue
            }

            let appleInfo = appleStartMap[idx]
            let appleLen = appleInfo?.len ?? 1

            // Prefer longest dictionary match containing Kanji when it spans further than CFStringTokenizer's split
            // (e.g. merging `図書` + `館` -> `図書館`, `日本` + `語` -> `日本語`).
            var chosenSurface: String?
            var chosenLen = appleLen
            var chosenEntry: VocabEntry?

            let upper = min(8, n - idx)
            if upper >= 2 {
                let firstCharStr = String(chars[idx])
                let startsWithIsolatedParticle = Self.isolatedLeadingParticles.contains(firstCharStr)
                for len in stride(from: upper, through: 2, by: -1) {
                    // Never merge a leading particle like `で` into an adjacent kanji word like `働く`.
                    if startsWithIsolatedParticle && containsKanji(String(chars[idx + 1])) {
                        continue
                    }
                    let sub = String(chars[idx..<(idx + len)])
                    if let entry = vocabMap[sub], containsKanji(sub) {
                        // Never merge a Kanji word with a trailing single-char particle (e.g. `今日` + `は`
                        // accidentally matching `今日は` = こんにちは) when the stem itself is a valid entry.
                        let lastCharStr = String(chars[idx + len - 1])
                        let stemBeforeParticle = String(chars[idx..<(idx + len - 1)])
                        if len > appleLen,
                           commonParticles.contains(lastCharStr),
                           vocabMap[stemBeforeParticle] != nil {
                            continue
                        }
                        if len > appleLen || (len == appleLen && appleInfo != nil) {
                            chosenSurface = sub
                            chosenLen = len
                            chosenEntry = entry
                            break
                        }
                    }
                }
            }

            let surface: String
            let entry: VocabEntry?
            if let cs = chosenSurface {
                surface = cs
                entry = chosenEntry
            } else if let apple = appleInfo, apple.len > 0 {
                // Split off leading isolated particle if CFStringTokenizer merged e.g. `で働く` into one token.
                let firstCharStr = String(chars[idx])
                if apple.len >= 2,
                   idx + 1 < n,
                   Self.isolatedLeadingParticles.contains(firstCharStr),
                   containsKanji(String(chars[idx + 1])) {
                    surface = firstCharStr
                    chosenLen = 1
                    entry = vocabMap[surface]
                } else {
                    surface = apple.text
                    chosenLen = apple.len
                    entry = vocabMap[surface]
                }
            } else {
                surface = String(ch)
                chosenLen = 1
                entry = vocabMap[surface]
            }

            let auxMeta = commonCopulaOrAux[surface]
            let reading: String
            if let entryReading = entry?.reading, !entryReading.isEmpty {
                reading = entryReading
            } else if let auxReading = auxMeta?.reading, !auxReading.isEmpty {
                reading = auxReading
            } else if containsKanji(surface) {
                reading = offlineHiraganaReading(for: surface)
            } else {
                reading = surface
            }
            let hanViet = entry?.hanViet ?? ""
            let shortGloss = entry?.cleanPrimaryGlossVi ?? auxMeta?.gloss ?? ""
            let category = classify(surface: surface, entry: entry, auxCategory: auxMeta?.cat)

            output.append(AnalyzedSentenceToken(
                id: nextID,
                surface: surface,
                reading: reading,
                hanViet: hanViet,
                shortGlossVi: shortGloss,
                category: category,
                vocabEntry: entry
            ))
            nextID += 1
            idx += max(1, chosenLen)
        }

        return output
    }

    /// Derives an offline Hiragana reading for any Japanese word or conjugated compound using Apple's
    /// local `CFStringTokenizer` Latin transcription + ICU `kCFStringTransformLatinHiragana` (zero network).
    public nonisolated static func offlineHiraganaReading(for surface: String) -> String {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, containsKanji(trimmed) else { return trimmed }

        let ns = trimmed as NSString
        let fullRange = CFRange(location: 0, length: ns.length)
        let locale = Locale(identifier: "ja-JP") as CFLocale
        guard let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            trimmed as CFString,
            fullRange,
            kCFStringTokenizerUnitWord,
            locale
        ) else {
            return ""
        }

        var parts: [String] = []
        var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
        while tokenType != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let tokenSlice = range.location != kCFNotFound && range.length > 0
                ? ns.substring(with: NSRange(location: range.location, length: range.length))
                : ""

            if let latinRef = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String, !latinRef.isEmpty {
                let normalizedLatin = latinRef
                    .replacingOccurrences(of: "n'", with: "nn")
                    .replacingOccurrences(of: "’", with: "")
                    .replacingOccurrences(of: "'", with: "")
                    .replacingOccurrences(of: " ", with: "")
                let mutable = NSMutableString(string: normalizedLatin)
                CFStringTransform(mutable, nil, kCFStringTransformLatinHiragana, false)
                let hira = JapaneseCharacterClassifier.katakanaToHiragana(mutable as String)
                if !hira.isEmpty && !containsKanji(hira) {
                    parts.append(hira)
                } else if !tokenSlice.isEmpty && !containsKanji(tokenSlice) {
                    parts.append(tokenSlice)
                }
            } else if !tokenSlice.isEmpty && !containsKanji(tokenSlice) {
                parts.append(JapaneseCharacterClassifier.katakanaToHiragana(tokenSlice))
            }
            tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
        }

        let joined = parts.joined()
        if joined.isEmpty || containsKanji(joined) {
            return ""
        }
        return joined
    }

    private static func cfStringSegments(_ text: String) -> [(start: Int, len: Int, text: String)] {
        let ns = text as NSString
        let fullRange = CFRange(location: 0, length: ns.length)
        let locale = Locale(identifier: "ja-JP") as CFLocale
        guard let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            text as CFString,
            fullRange,
            kCFStringTokenizerUnitWord,
            locale
        ) else {
            return []
        }

        var utf16ToChar: [Int: Int] = [0: 0]
        utf16ToChar.reserveCapacity(text.count + 1)
        var uOffset = 0
        for (cIdx, ch) in text.enumerated() {
            uOffset += ch.utf16.count
            utf16ToChar[uOffset] = cIdx + 1
        }

        var segments: [(start: Int, len: Int, text: String)] = []
        var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
        while tokenType != [] {
            let cfRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if cfRange.location != kCFNotFound, cfRange.length > 0 {
                let startChar = utf16ToChar[cfRange.location]
                let endChar = utf16ToChar[cfRange.location + cfRange.length]
                if let s = startChar, let e = endChar, e > s {
                    let sub = ns.substring(with: NSRange(location: cfRange.location, length: cfRange.length))
                    segments.append((s, e - s, sub))
                }
            }
            tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
        }
        return segments
    }

    private static func containsBoundaryNoise(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.punctuationCharacters.contains(scalar)
        }
    }

    private static func containsKanji(_ s: String) -> Bool {
        JapaneseCharacterClassifier.containsKanji(s)
    }

    private static func isPunctuationChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
    }

    private static func classify(
        surface: String,
        entry: VocabEntry?,
        auxCategory: SentenceTokenCategory?
    ) -> SentenceTokenCategory {
        if let auxCategory {
            return auxCategory
        }
        if commonParticles.contains(surface) {
            return .particle
        }
        if let pos = entry?.posTags {
            let joined = pos.joined(separator: " ").lowercased()
            if joined.contains("prt") || joined.contains("particle") {
                return .particle
            }
            if joined.contains("v1") || joined.contains("v5") || joined.contains("vs")
                || joined.contains("vk") || joined.contains("verb") || joined.contains("aux-v") {
                return .verb
            }
            if joined.contains("adj") || joined.contains("adjective") {
                return .adjective
            }
            if joined.contains("exp") || joined.contains("expression") || joined.contains("int") || joined.contains("conj") {
                return .expression
            }
            if joined.contains("n") || joined.contains("pn") || joined.contains("noun") {
                return .noun
            }
        }
        return containsKanji(surface) ? .noun : .other
    }
}
