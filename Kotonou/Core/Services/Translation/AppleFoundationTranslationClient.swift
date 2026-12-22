import Foundation
import OSLog
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum AppleFoundationClientError: LocalizedError, Sendable, Equatable {
    case unavailable(String)
    case contextTooLong(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason):
            return reason
        case .contextTooLong(let reason):
            return reason
        case .emptyResponse:
            return "Apple Intelligence không trả về nội dung."
        }
    }
}

public protocol AppleFoundationTranslating: Sendable {
    var isAvailable: Bool { get }
    var unavailabilityReason: String? { get }
    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult
    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation
    func translateExampleSentence(jpText: String, englishText: String) async throws -> String
    func translateVocabGloss(headword: String, englishGloss: String) async throws -> String
}

public extension AppleFoundationTranslating {
    func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        let res = try await translateSentence(text: jpText, direction: .jaToVi)
        return res.translatedText
    }

    func translateVocabGloss(headword: String, englishGloss: String) async throws -> String {
        try await translateExampleSentence(jpText: headword, englishText: englishGloss)
    }
}

/// On-device Apple Intelligence translation engine powered by `FoundationModels` (`SystemLanguageModel`).
/// Enforces ~4K context-window prompt guards and checks Vietnamese locale support cleanly
/// (returning a calm Vietnamese fallback message on iOS 26.0 devices where Vietnamese FoundationModels isn't active).
public final class AppleFoundationTranslationClient: AppleFoundationTranslating {
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "AppleIntelligence")
    public nonisolated static let maxPromptCharacters: Int = 2_800

    public init() {}

    public var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.availability == .available else { return false }
            return Self.supportsTargetLocale(model: model, identifier: "vi")
        }
        #endif
        return false
    }

    public var unavailabilityReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                if !Self.supportsTargetLocale(model: model, identifier: "vi") {
                    return "Apple Intelligence trên phiên bản hệ điều hành này chưa hỗ trợ tiếng Việt (cần iOS 26.1+ / macOS 26.1+ hoặc dùng Google / Gemini)."
                }
                return nil
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return "Thiết bị chưa hỗ trợ Apple Intelligence."
                case .appleIntelligenceNotEnabled:
                    return "Apple Intelligence đang tắt trong Cài đặt hệ thống."
                case .modelNotReady:
                    return "Mô hình Apple Intelligence đang được tải xuống trên thiết bị."
                @unknown default:
                    return "Apple Intelligence tạm chưa sẵn sàng."
                }
            @unknown default:
                return "Apple Intelligence tạm chưa sẵn sàng."
            }
        }
        #endif
        return "Yêu cầu iOS 26 / macOS 26 trở lên để chạy Apple Intelligence."
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static func supportsTargetLocale(model: SystemLanguageModel, identifier: String) -> Bool {
        model.supportsLocale(Locale(identifier: identifier))
    }
    #endif

    public nonisolated static func boundedPromptSegment(_ text: String, maxChars: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxChars, maxChars > 3 else { return trimmed }
        return String(trimmed.prefix(maxChars - 1)) + "…"
    }

    public func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard isAvailable else {
                throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng.")
            }

            let safeText = Self.boundedPromptSegment(text, maxChars: Self.maxPromptCharacters)
            let instructions = direction == .jaToVi
                ? "You are a concise Japanese-to-Vietnamese translator. Keep register and naturalnessNote brief in Vietnamese (or empty if unneeded)."
                : "You are a concise Vietnamese-to-Japanese translator. Default to polite standard Japanese unless casual. Keep register and naturalnessNote brief in Vietnamese."

            let prompt = direction == .jaToVi
                ? "Dịch câu tiếng Nhật sau sang tiếng Việt tự nhiên:\n\(safeText)"
                : "Dịch câu tiếng Việt sau sang tiếng Nhật tự nhiên:\n\(safeText)"

            let session = LanguageModelSession(instructions: instructions)
            do {
                let response = try await session.respond(
                    to: prompt,
                    generating: AppleSentenceGenerable.self,
                    includeSchemaInPrompt: true
                )
                let payload = response.content
                let clean = payload.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else {
                    throw AppleFoundationClientError.emptyResponse
                }
                Self.logger.info("Apple Intelligence sentence translation succeeded.")
                return SentenceTranslationResult(
                    translatedText: clean,
                    naturalnessNote: payload.naturalnessNote.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    register: payload.register.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    source: .appleIntelligence
                )
            } catch let error as AppleFoundationClientError {
                throw error
            } catch {
                throw Self.mapModelError(error)
            }
        }
        #endif
        throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa khả dụng.")
    }

    public nonisolated static func vocabGlossPrompt(headword: String, englishGloss: String) -> String {
        let safeHeadword = boundedPromptSegment(headword, maxChars: 64)
        let safeGloss = boundedPromptSegment(VocabEntry.stripEnglishMarker(englishGloss), maxChars: 360)
        return """
        Dịch ngắn gọn nghĩa từ điển sau sang tiếng Việt cho từ tiếng Nhật "\(safeHeadword)".
        Chỉ trả về các nghĩa ngắn cách nhau bằng dấu ";", không viết câu văn hay giải thích thêm.
        Nghĩa tiếng Anh: \(safeGloss)
        """
    }

    public func translateVocabGloss(headword: String, englishGloss: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard isAvailable else {
                throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng.")
            }

            let prompt = Self.vocabGlossPrompt(headword: headword, englishGloss: englishGloss)
            let session = LanguageModelSession(
                instructions: "You are a concise Japanese-Vietnamese dictionary editor. Return only short Vietnamese dictionary meanings separated by semicolons, with no extra sentences or explanations."
            )
            do {
                let response = try await session.respond(
                    to: Self.boundedPromptSegment(prompt, maxChars: Self.maxPromptCharacters),
                    generating: AppleVocabGlossGenerable.self,
                    includeSchemaInPrompt: true
                )
                let clean = response.content.glossVi.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else {
                    throw AppleFoundationClientError.emptyResponse
                }
                Self.logger.info("Apple Intelligence vocab gloss translation succeeded.")
                return clean
            } catch let error as AppleFoundationClientError {
                throw error
            } catch {
                throw Self.mapModelError(error)
            }
        }
        #endif
        throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa khả dụng.")
    }

    public func translateExampleSentence(jpText: String, englishText: String) async throws -> String {
        let contextText = "\(jpText)\n(\(VocabEntry.stripEnglishMarker(englishText)))"
        let result = try await translateSentence(text: contextText, direction: .jaToVi)
        return result.translatedText
    }

    public func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard isAvailable else {
                throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng.")
            }

            let cappedExamples = Array(examples.prefix(5))
            let exampleLines = cappedExamples.enumerated().map { idx, ex in
                "\(idx + 1). JP: \(Self.boundedPromptSegment(ex.jpText, maxChars: 120)) | EN: \(Self.boundedPromptSegment(VocabEntry.stripEnglishMarker(ex.viText), maxChars: 120))"
            }.joined(separator: "\n")

            let safeShort = Self.boundedPromptSegment(VocabEntry.stripEnglishMarker(entry.shortMeaningVi), maxChars: 180)
            let safeForm = Self.boundedPromptSegment(entry.formation, maxChars: 180)
            let safeExp = Self.boundedPromptSegment(VocabEntry.stripEnglishMarker(entry.explanationVi), maxChars: 750)
            let safeNotes = Self.boundedPromptSegment(VocabEntry.stripEnglishMarker(entry.notesVi), maxChars: 350)

            let prompt = """
            Dịch mục ngữ pháp sau sang tiếng Việt, giữ ký hiệu tiếng Nhật. Trả về đúng \(cappedExamples.count) ví dụ.
            Mẫu: \(entry.pattern) (\(entry.patternKana))
            Nghĩa: \(safeShort)
            Cấu trúc: \(safeForm)
            Giải thích: \(safeExp)
            Lưu ý: \(safeNotes)
            Ví dụ:
            \(exampleLines.isEmpty ? "(Không có)" : exampleLines)
            """

            let session = LanguageModelSession(
                instructions: "Translate Japanese grammar explanations and examples concisely into clear Vietnamese."
            )
            do {
                let response = try await session.respond(
                    to: Self.boundedPromptSegment(prompt, maxChars: Self.maxPromptCharacters),
                    generating: AppleGrammarGenerable.self,
                    includeSchemaInPrompt: true
                )
                let payload = response.content

                var exMap: [Int64: String] = [:]
                for (idx, ex) in cappedExamples.enumerated() where idx < payload.examplesVi.count {
                    let vi = payload.examplesVi[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !vi.isEmpty {
                        exMap[ex.id] = vi
                    }
                }

                let shortVi = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
                let formVi = payload.formationVi.trimmingCharacters(in: .whitespacesAndNewlines)
                let expVi = payload.explanationVi.trimmingCharacters(in: .whitespacesAndNewlines)
                let notesVi = payload.usageNotesVi.trimmingCharacters(in: .whitespacesAndNewlines)

                return CachedGrammarTranslation(
                    shortMeaningVi: shortVi.isEmpty ? VocabEntry.stripEnglishMarker(entry.shortMeaningVi) : shortVi,
                    explanationVi: expVi.isEmpty ? VocabEntry.stripEnglishMarker(entry.explanationVi) : expVi,
                    notesVi: notesVi,
                    exampleViByID: exMap,
                    formationVi: formVi.isEmpty ? entry.formation : formVi,
                    engineSource: .appleIntelligence
                )
            } catch let error as AppleFoundationClientError {
                throw error
            } catch {
                throw Self.mapModelError(error)
            }
        }
        #endif
        throw AppleFoundationClientError.unavailable(unavailabilityReason ?? "Apple Intelligence chưa khả dụng.")
    }

    private nonisolated static func mapModelError(_ error: Error) -> AppleFoundationClientError {
        let desc = error.localizedDescription.lowercased()
        if desc.contains("context") || desc.contains("token") || desc.contains("length") {
            return .contextTooLong("Nội dung vượt quá giới hạn xử lý trực tiếp trên thiết bị. Bạn có thể chuyển sang Google Translate hoặc Gemini.")
        }
        if desc.contains("locale") || desc.contains("language") || desc.contains("unsupported") {
            return .unavailable("Apple Intelligence trên thiết bị này chưa hỗ trợ tiếng Việt — hãy chuyển sang Google Translate hoặc Gemini.")
        }
        return .unavailable("Apple Intelligence chưa xử lý được nội dung này. Bạn có thể chuyển sang Google Translate hoặc Gemini.")
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Structured Japanese-Vietnamese sentence translation")
private struct AppleSentenceGenerable: Sendable {
    @Guide(description: "Natural translated sentence in target language")
    var translatedText: String

    @Guide(description: "Short politeness register label in Vietnamese, e.g. 'Lịch sự (です/ます)', or empty string")
    var register: String

    @Guide(description: "Brief 1-sentence nuance note in Vietnamese if helpful, otherwise empty string")
    var naturalnessNote: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Concise Vietnamese dictionary gloss for a Japanese vocabulary entry")
private struct AppleVocabGlossGenerable: Sendable {
    @Guide(description: "Concise Vietnamese dictionary meaning(s) separated by semicolons, no explanations")
    var glossVi: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Structured Japanese grammar translation into Vietnamese")
private struct AppleGrammarGenerable: Sendable {
    @Guide(description: "Short Vietnamese meaning of the grammar pattern")
    var meaningVi: String

    @Guide(description: "Formation pattern keeping Japanese grammar tokens with Vietnamese labels")
    var formationVi: String

    @Guide(description: "Clear Vietnamese explanation of grammar usage")
    var explanationVi: String

    @Guide(description: "Brief usage notes in Vietnamese, or empty string if none")
    var usageNotesVi: String

    @Guide(description: "Vietnamese translations for each example sentence in order")
    var examplesVi: [String]
}
#endif

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
