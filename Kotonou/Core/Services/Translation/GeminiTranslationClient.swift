import Foundation
import OSLog

public enum GeminiClientError: LocalizedError, Sendable, Equatable {
    case notConfigured
    case invalidEndpoint
    case rateLimited
    case httpError(Int)
    case emptyResponse
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Chưa cấu hình khoá API Google AI Studio."
        case .invalidEndpoint:
            return "Địa chỉ máy chủ Google AI hoặc Proxy không hợp lệ (bắt buộc HTTPS)."
        case .rateLimited:
            return "Mô hình tạm vượt giới hạn yêu cầu (HTTP 429)."
        case .httpError(let code):
            return "Lỗi kết nối Google AI (HTTP \(code))."
        case .emptyResponse:
            return "Mô hình không trả về nội dung."
        case .decodingFailed(let detail):
            return "Không giải mã được JSON từ Google AI: \(detail)"
        }
    }
}

public protocol GeminiTranslating: Sendable {
    var isConfigured: Bool { get }
    func translateSentence(text: String, direction: TranslateDirection, modelID: String) async throws -> SentenceTranslationResult
    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String) async throws -> CachedGrammarTranslation
    func generateVocabExamples(entry: VocabEntry, count: Int, modelID: String) async throws -> [GeneratedVocabExample]
    func translateEnglishGloss(_ englishText: String, headword: String, modelID: String) async throws -> String
    func translateExampleSentence(jpText: String, englishText: String, modelID: String) async throws -> String
    func testConnection(modelID: String) async -> (isSuccess: Bool, message: String)
}

public extension GeminiTranslating {
    func translateSentence(text: String, direction: TranslateDirection) async throws -> SentenceTranslationResult {
        try await translateSentence(text: text, direction: direction, modelID: GeminiConfigStore.defaultModel)
    }

    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence]) async throws -> CachedGrammarTranslation {
        try await translateGrammarFull(entry: entry, examples: examples, modelID: GeminiConfigStore.defaultModel)
    }

    func generateVocabExamples(entry: VocabEntry, count: Int) async throws -> [GeneratedVocabExample] {
        try await generateVocabExamples(entry: entry, count: count, modelID: GeminiConfigStore.defaultModel)
    }

    func translateEnglishGloss(_ englishText: String, headword: String) async throws -> String {
        try await translateEnglishGloss(englishText, headword: headword, modelID: GeminiConfigStore.defaultModel)
    }

    func translateExampleSentence(jpText: String, englishText: String, modelID: String) async throws -> String {
        try await translateEnglishGloss(englishText, headword: jpText, modelID: modelID)
    }

    func testConnection() async -> (isSuccess: Bool, message: String) {
        await testConnection(modelID: GeminiConfigStore.defaultModel)
    }
}

public final class GeminiTranslationClient: GeminiTranslating {
    private static let usageLogger = Logger(subsystem: "com.kotonou.app", category: "GeminiUsage")

    private let configStore: GeminiConfigStore
    private let session: URLSession

    public var isConfigured: Bool {
        configStore.isConfigured
    }

    public init(configStore: GeminiConfigStore = GeminiConfigStore(), session: URLSession? = nil) {
        self.configStore = configStore
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 10.0
            cfg.timeoutIntervalForResource = 15.0
            cfg.waitsForConnectivity = false
            cfg.httpMaximumConnectionsPerHost = 2
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - Public Operations

    public func translateSentence(
        text: String,
        direction: TranslateDirection,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> SentenceTranslationResult {
        let prompt: String
        if direction == .jaToVi {
            prompt = """
            Bạn là biên dịch viên Nhật – Việt. Dịch câu tiếng Nhật sau sang tiếng Việt tự nhiên, giữ đúng sắc thái lịch sự/suồng sã.
            Chỉ trả về JSON thuần với schema:
            {"translatedText": string, "register": string|null, "naturalnessNote": string|null}
            Trong đó "register" mô tả ngắn mức độ (vd: "Lịch sự (です/ます)", "Thân mật", "Trang trọng"), còn "naturalnessNote" là ghi chú sắc thái ngắn <= 1 câu nếu hữu ích (nếu không cần thì null).
            Câu tiếng Nhật:
            \(text)
            """
        } else {
            prompt = """
            Bạn là biên dịch viên Việt – Nhật. Dịch câu tiếng Việt sau sang tiếng Nhật tự nhiên (thể lịch sự tiêu chuẩn trừ khi câu gốc rõ ràng suồng sã).
            Chỉ trả về JSON thuần với schema:
            {"translatedText": string, "register": string|null, "naturalnessNote": string|null}
            Câu tiếng Việt:
            \(text)
            """
        }

        let payload = try await performJSONPrompt(GeminiSentenceDTO.self, prompt: prompt, modelID: modelID, reason: "sentence")
        let clean = payload.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }

        return SentenceTranslationResult(
            translatedText: clean,
            naturalnessNote: payload.naturalnessNote?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            register: payload.register?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            source: TranslationEngineSource.from(modelID: modelID)
        )
    }

    public func translateGrammarFull(
        entry: GrammarEntry,
        examples: [ExampleSentence],
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> CachedGrammarTranslation {
        let exampleLines = examples.enumerated().map { idx, ex in
            "\(idx + 1). JP: \(ex.jpText) | CurrentGloss: \(VocabEntry.stripEnglishMarker(ex.viText))"
        }.joined(separator: "\n")

        let prompt = """
        Bạn là giáo viên tiếng Nhật dạy cho người Việt. Hãy dịch và biên tập TOÀN BỘ mẫu ngữ pháp sau sang tiếng Việt rõ ràng, dễ học, giữ nguyên ký hiệu cấu trúc ngữ pháp tiếng Nhật (như V-て, N + の, Adj-くない).
        Chỉ trả về JSON thuần theo đúng schema:
        {
          "meaningVi": string,
          "formationVi": string,
          "explanationVi": string,
          "usageNotesVi": string,
          "examplesVi": [string]
        }
        Yêu cầu:
        - "examplesVi" phải có đúng \(examples.count) phần tử theo đúng thứ tự các ví dụ bên dưới.
        - Nếu mục Notes gốc trống, có thể để "" hoặc bổ sung lưu ý ngắn gọn hữu ích.

        Mẫu ngữ pháp: \(entry.pattern) (Kana: \(entry.patternKana))
        Meaning gốc: \(VocabEntry.stripEnglishMarker(entry.shortMeaningVi))
        Formation gốc: \(entry.formation)
        Explanation gốc: \(VocabEntry.stripEnglishMarker(entry.explanationVi))
        Notes gốc: \(VocabEntry.stripEnglishMarker(entry.notesVi))
        Ví dụ (\(examples.count)):
        \(exampleLines.isEmpty ? "(Không có)" : exampleLines)
        """

        let payload = try await performJSONPrompt(GeminiGrammarPayload.self, prompt: prompt, modelID: modelID, reason: "grammar")
        var exMap: [Int64: String] = [:]
        for (idx, ex) in examples.enumerated() where idx < payload.examplesVi.count {
            let vi = payload.examplesVi[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if !vi.isEmpty {
                exMap[ex.id] = vi
            }
        }

        let cleanShort = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanForm = payload.formationVi.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExp = payload.explanationVi.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotes = payload.usageNotesVi.trimmingCharacters(in: .whitespacesAndNewlines)

        return CachedGrammarTranslation(
            shortMeaningVi: cleanShort.isEmpty ? VocabEntry.stripEnglishMarker(entry.shortMeaningVi) : cleanShort,
            explanationVi: cleanExp.isEmpty ? VocabEntry.stripEnglishMarker(entry.explanationVi) : cleanExp,
            notesVi: cleanNotes,
            exampleViByID: exMap,
            formationVi: cleanForm.isEmpty ? entry.formation : cleanForm,
            engineSource: TranslationEngineSource.from(modelID: modelID)
        )
    }

    public func generateVocabExamples(
        entry: VocabEntry,
        count: Int = 3,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> [GeneratedVocabExample] {
        let clampedCount = min(max(1, count), 5)
        let prompt = """
        Tạo \(clampedCount) câu ví dụ tiếng Nhật tự nhiên, hữu ích cho người học sử dụng từ vựng dưới đây (kèm cách đọc Hiragana đầy đủ và nghĩa tiếng Việt tự nhiên).
        Chỉ trả về JSON thuần:
        {"examples": [{"japanese": string, "reading": string, "vietnamese": string}]}
        Từ vựng: \(entry.headword) (\(entry.reading)) — Nghĩa: \(entry.cleanPrimaryGlossVi)
        """

        let envelope = try await performJSONPrompt(GeminiExamplesDTO.self, prompt: prompt, modelID: modelID, reason: "examples")
        let valid = envelope.examples.compactMap { item -> GeneratedVocabExample? in
            let jp = item.japanese.trimmingCharacters(in: .whitespacesAndNewlines)
            let rd = item.reading.trimmingCharacters(in: .whitespacesAndNewlines)
            let vi = item.vietnamese.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !jp.isEmpty, !vi.isEmpty else { return nil }
            return GeneratedVocabExample(japanese: jp, reading: rd.isEmpty ? jp : rd, vietnamese: vi)
        }
        guard !valid.isEmpty else { throw GeminiClientError.emptyResponse }
        return Array(valid.prefix(clampedCount))
    }

    public func translateEnglishGloss(
        _ englishText: String,
        headword: String,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> String {
        let prompt = """
        Dịch ngắn gọn, chuẩn xác nghĩa từ điển tiếng Anh sau sang tiếng Việt cho từ tiếng Nhật "\(headword)".
        Chỉ trả về JSON thuần: {"meaningVi": string}
        Nội dung gốc: \(englishText)
        """
        let payload = try await performJSONPrompt(GeminiGlossDTO.self, prompt: prompt, modelID: modelID, reason: "gloss")
        let clean = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }
        return clean
    }

    public func translateExampleSentence(
        jpText: String,
        englishText: String,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> String {
        let prompt = """
        Dịch câu ví dụ tiếng Nhật sau sang tiếng Việt tự nhiên, dựa trên ngữ cảnh Nhật + bản dịch tiếng Anh tham khảo.
        Chỉ trả về JSON thuần: {"meaningVi": string}
        Tiếng Nhật: \(jpText)
        Tiếng Anh: \(VocabEntry.stripEnglishMarker(englishText))
        """
        let payload = try await performJSONPrompt(GeminiGlossDTO.self, prompt: prompt, modelID: modelID, reason: "examples")
        let clean = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }
        return clean
    }

    public func testConnection(modelID: String = GeminiConfigStore.defaultModel) async -> (isSuccess: Bool, message: String) {
        guard configStore.isConfigured else {
            return (false, "Chưa nhập khoá API Google AI Studio hoặc Proxy URL hợp lệ.")
        }
        do {
            let result = try await performJSONPrompt(
                GeminiPingDTO.self,
                prompt: "Trả lời duy nhất JSON: {\"ok\": true}",
                modelID: modelID,
                reason: "testConnection"
            )
            if result.ok {
                return (true, "Đã kết nối • \(modelID)")
            }
            return (false, "Phản hồi không hợp lệ từ \(modelID).")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Transport & JSON Decoding

    private func performJSONPrompt<T: Decodable>(
        _ type: T.Type,
        prompt: String,
        modelID: String,
        reason: String
    ) async throws -> T {
        let activeModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? GeminiConfigStore.defaultModel
            : modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard configStore.isConfigured else { throw GeminiClientError.notConfigured }
        guard let url = configStore.endpointURL(for: activeModel) else { throw GeminiClientError.invalidEndpoint }

        let isGemma = activeModel.lowercased().contains("gemma")
        return try await executeGenerateContent(
            type,
            url: url,
            prompt: prompt,
            modelID: activeModel,
            reason: reason,
            includeJSONMimeType: !isGemma,
            includeGenerationConfig: true,
            allowGemmaConfigFallbackOn400: isGemma
        )
    }

    private func executeGenerateContent<T: Decodable>(
        _ type: T.Type,
        url: URL,
        prompt: String,
        modelID: String,
        reason: String,
        includeJSONMimeType: Bool,
        includeGenerationConfig: Bool,
        allowGemmaConfigFallbackOn400: Bool
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = configStore.apiKey
        if !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        if !configStore.proxyURLString.isEmpty {
            request.setValue(modelID, forHTTPHeaderField: "X-Kotonou-Model")
        }

        // Fold all instructions cleanly inside the `user` role message (no `systemInstruction`)
        // so both Gemini and Gemma models execute uniformly.
        let generationConfig: GeminiGenerationConfig? = includeGenerationConfig
            ? GeminiGenerationConfig(
                responseMimeType: includeJSONMimeType ? "application/json" : nil,
                temperature: 0.2
            )
            : nil
        let body = GeminiGenerateRequest(
            contents: [GeminiContent(role: "user", parts: [GeminiPart(text: prompt)])],
            generationConfig: generationConfig
        )
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=-1 prompt=0 output=0 thoughts=0 cached=false")
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=0 prompt=0 output=0 thoughts=0 cached=false")
            throw GeminiClientError.emptyResponse
        }
        if http.statusCode == 400 && allowGemmaConfigFallbackOn400 {
            Self.usageLogger.notice("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=400 retrying once without generationConfig")
            return try await executeGenerateContent(
                type,
                url: url,
                prompt: prompt,
                modelID: modelID,
                reason: reason,
                includeJSONMimeType: false,
                includeGenerationConfig: false,
                allowGemmaConfigFallbackOn400: false
            )
        }
        guard (200...299).contains(http.statusCode) else {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=\(http.statusCode) prompt=0 output=0 thoughts=0 cached=false")
            if http.statusCode == 429 {
                throw GeminiClientError.rateLimited
            }
            throw GeminiClientError.httpError(http.statusCode)
        }

        let envelope = try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
        let promptTokens = envelope.usageMetadata?.promptTokenCount ?? 0
        let outputTokens = envelope.usageMetadata?.candidatesTokenCount ?? 0
        let thoughtTokens = envelope.usageMetadata?.thoughtsTokenCount ?? 0
        Self.usageLogger.info("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=\(http.statusCode) prompt=\(promptTokens) output=\(outputTokens) thoughts=\(thoughtTokens) cached=false")

        guard let rawText = envelope.candidates?
            .first?
            .content?
            .parts?
            .compactMap(\.text)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawText.isEmpty else {
            throw GeminiClientError.emptyResponse
        }

        let strippedJSON = Self.stripMarkdownFences(rawText)
        guard let jsonData = strippedJSON.data(using: .utf8) else {
            throw GeminiClientError.decodingFailed("UTF-8 conversion failed")
        }
        do {
            return try JSONDecoder().decode(T.self, from: jsonData)
        } catch {
            throw GeminiClientError.decodingFailed(error.localizedDescription)
        }
    }

    public nonisolated static func stripMarkdownFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            } else {
                text = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
        }
        // Extract first JSON object slice if Gemma wraps prose around JSON.
        if let firstBrace = text.firstIndex(of: "{"),
           let lastBrace = text.lastIndex(of: "}"),
           firstBrace <= lastBrace,
           firstBrace != text.startIndex || text.index(after: lastBrace) != text.endIndex {
            text = String(text[firstBrace...lastBrace])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Private Wire DTOs

private struct GeminiGenerateRequest: Encodable {
    let contents: [GeminiContent]
    let generationConfig: GeminiGenerationConfig?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(contents, forKey: .contents)
        if let generationConfig {
            try container.encode(generationConfig, forKey: .generationConfig)
        }
    }

    enum CodingKeys: String, CodingKey {
        case contents
        case generationConfig
    }
}

private struct GeminiContent: Codable {
    let role: String?
    let parts: [GeminiPart]?
}

private struct GeminiPart: Codable {
    let text: String?
}

private struct GeminiGenerationConfig: Encodable {
    let responseMimeType: String?
    let temperature: Double

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let responseMimeType {
            try container.encode(responseMimeType, forKey: .responseMimeType)
        }
        try container.encode(temperature, forKey: .temperature)
    }

    enum CodingKeys: String, CodingKey {
        case responseMimeType
        case temperature
    }
}

private struct GeminiGenerateResponse: Decodable {
    struct Candidate: Decodable {
        let content: GeminiContent?
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?
    }
    let candidates: [Candidate]?
    let usageMetadata: UsageMetadata?
}

private struct GeminiSentenceDTO: Decodable {
    let translatedText: String
    let naturalnessNote: String?
    let register: String?
}

private struct GeminiExamplesDTO: Decodable {
    let examples: [GeneratedVocabExample]
}

private struct GeminiGlossDTO: Decodable {
    let meaningVi: String
}

private struct GeminiPingDTO: Decodable {
    let ok: Bool
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
