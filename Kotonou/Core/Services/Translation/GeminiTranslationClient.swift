import Foundation
import OSLog

public enum GeminiClientError: LocalizedError, Sendable, Equatable {
    case notConfigured
    case invalidEndpoint
    case unauthorized(Int)
    case modelNotFound(String)
    case rateLimited
    case responseTooLarge
    case httpError(Int)
    case emptyResponse
    case decodingFailed(String)

    public var isModelNotFound: Bool {
        if case .modelNotFound = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Chưa cấu hình khoá API Google AI Studio."
        case .invalidEndpoint:
            return "Địa chỉ máy chủ Google AI hoặc Proxy không hợp lệ (bắt buộc HTTPS)."
        case .unauthorized(let code):
            return "Khoá API Google AI Studio không hợp lệ hoặc bị từ chối (HTTP \(code)). Vui lòng kiểm tra lại trong Cài đặt."
        case .modelNotFound(let modelID):
            return "Mô hình \(modelID) không còn khả dụng (HTTP 404). Hãy nhấn \"Làm mới danh sách model\" trong Cài đặt."
        case .rateLimited:
            return "Mô hình tạm vượt giới hạn yêu cầu (HTTP 429). Bạn có thể chuyển sang Apple Intelligence hoặc Google Translate."
        case .responseTooLarge:
            return "Phản hồi từ Google AI vượt quá giới hạn an toàn (2 MB)."
        case .httpError(let code):
            return "Lỗi kết nối Google AI (HTTP \(code))."
        case .emptyResponse:
            return "Mô hình không trả về nội dung."
        case .decodingFailed(let detail):
            return "Không giải mã được JSON từ Google AI: \(detail)"
        }
    }
}

/// Learned per-model request compatibility flags persisted in `UserDefaults` so future requests
/// succeed on attempt 1 after Google updates schemas or deprecates parameters.
public struct ModelCapabilityProfile: Codable, Sendable, Equatable {
    public var supportsSystemInstruction: Bool
    public var supportsJSONMimeType: Bool
    public var supportsThinkingBudgetZero: Bool
    public var supportsGenerationConfig: Bool

    public init(
        supportsSystemInstruction: Bool,
        supportsJSONMimeType: Bool,
        supportsThinkingBudgetZero: Bool,
        supportsGenerationConfig: Bool = true
    ) {
        self.supportsSystemInstruction = supportsSystemInstruction
        self.supportsJSONMimeType = supportsJSONMimeType
        self.supportsThinkingBudgetZero = supportsThinkingBudgetZero
        self.supportsGenerationConfig = supportsGenerationConfig
    }

    public static func defaultProfile(for modelID: String) -> ModelCapabilityProfile {
        let lower = GeminiConfigStore.normalizeModelID(modelID).lowercased()
        if lower.contains("gemma") {
            return ModelCapabilityProfile(
                supportsSystemInstruction: false,
                supportsJSONMimeType: false,
                supportsThinkingBudgetZero: false,
                supportsGenerationConfig: true
            )
        }
        return ModelCapabilityProfile(
            supportsSystemInstruction: true,
            supportsJSONMimeType: true,
            supportsThinkingBudgetZero: lower.contains("flash"),
            supportsGenerationConfig: true
        )
    }

    /// Inspects an HTTP 400 error body and downgrades only explicitly rejected capability fields.
    /// Returns `nil` when the error is unrelated to schema/parameter support (so we never retry blind 400s).
    public func downgraded(forErrorBody body: String, modelID: String) -> ModelCapabilityProfile? {
        let lower = body.lowercased()
        var next = self
        var didChange = false

        let isSystemRejected = lower.contains("systeminstruction")
            || lower.contains("system_instruction")
            || lower.contains("developer instruction")
        if isSystemRejected && next.supportsSystemInstruction {
            next.supportsSystemInstruction = false
            didChange = true
        }

        let isMimeRejected = lower.contains("responsemimetype")
            || lower.contains("response_mime_type")
            || lower.contains("json mode")
            || lower.contains("mime type")
        if isMimeRejected && next.supportsJSONMimeType {
            next.supportsJSONMimeType = false
            didChange = true
        }

        let isThinkingRejected = lower.contains("thinkingconfig")
            || lower.contains("thinking_config")
            || lower.contains("thinkingbudget")
            || lower.contains("thinking_budget")
        if isThinkingRejected && next.supportsThinkingBudgetZero {
            next.supportsThinkingBudgetZero = false
            didChange = true
        }

        let isGemma = GeminiConfigStore.normalizeModelID(modelID).lowercased().contains("gemma")
        let isGenConfigRejected = lower.contains("generationconfig")
            || lower.contains("generation_config")
            || (isGemma && (lower.contains("unsupported") || lower.contains("not supported") || lower.contains("unknown name")))
        if isGenConfigRejected && next.supportsGenerationConfig {
            next.supportsGenerationConfig = false
            next.supportsJSONMimeType = false
            next.supportsThinkingBudgetZero = false
            didChange = true
        }

        return didChange ? next : nil
    }
}

public final class ModelCapabilityProfileStore: Sendable {
    public static let defaultsKey = "kotonou.gemini.capability_profiles_v1"

    private let configStore: GeminiConfigStore
    private let lock = NSLock()

    public init(configStore: GeminiConfigStore) {
        self.configStore = configStore
    }

    public func profile(for modelID: String) -> ModelCapabilityProfile {
        let key = GeminiConfigStore.normalizeModelID(modelID).lowercased()
        lock.lock()
        defer { lock.unlock() }
        if let stored = readAllUnlocked()[key] {
            return stored
        }
        return ModelCapabilityProfile.defaultProfile(for: modelID)
    }

    public func save(_ profile: ModelCapabilityProfile, for modelID: String) {
        let key = GeminiConfigStore.normalizeModelID(modelID).lowercased()
        guard !key.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var all = readAllUnlocked()
        all[key] = profile
        if all.count > 50 {
            let removable = all.keys.filter { $0 != key }.sorted()
            let excess = all.count - 50
            for oldKey in removable.prefix(excess) {
                all.removeValue(forKey: oldKey)
            }
        }
        if let data = try? JSONEncoder().encode(all) {
            configStore.userDefaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private func readAllUnlocked() -> [String: ModelCapabilityProfile] {
        guard let data = configStore.userDefaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([String: ModelCapabilityProfile].self, from: data) else {
            return [:]
        }
        return decoded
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
    private let catalogService: GeminiModelCatalogService?
    private let profileStore: ModelCapabilityProfileStore
    private let session: URLSession

    public var isConfigured: Bool {
        configStore.isConfigured
    }

    public init(
        configStore: GeminiConfigStore = GeminiConfigStore(),
        catalogService: GeminiModelCatalogService? = nil,
        profileStore: ModelCapabilityProfileStore? = nil,
        session: URLSession? = nil
    ) {
        self.configStore = configStore
        self.catalogService = catalogService
        self.profileStore = profileStore ?? ModelCapabilityProfileStore(configStore: configStore)
        self.session = session ?? SecureNetworkSession.makeTranslationSession()
    }

    // MARK: - Public Operations

    public func translateSentence(
        text: String,
        direction: TranslateDirection,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> SentenceTranslationResult {
        let systemPrompt: String
        let userContent: String
        if direction == .jaToVi {
            systemPrompt = """
            Bạn là biên dịch viên Nhật – Việt. Dịch câu tiếng Nhật sau sang tiếng Việt tự nhiên, giữ đúng sắc thái lịch sự/suồng sã.
            Chỉ trả về JSON thuần với schema:
            {"translatedText": string, "register": string|null, "naturalnessNote": string|null}
            Trong đó "register" mô tả ngắn mức độ (vd: "Lịch sự (です/ます)", "Thân mật", "Trang trọng"), còn "naturalnessNote" là ghi chú sắc thái ngắn <= 1 câu nếu hữu ích (nếu không cần thì null).
            """
            userContent = "Câu tiếng Nhật:\n\(text)"
        } else {
            systemPrompt = """
            Bạn là biên dịch viên Việt – Nhật. Dịch câu tiếng Việt sau sang tiếng Nhật tự nhiên (thể lịch sự tiêu chuẩn trừ khi câu gốc rõ ràng suồng sã).
            Chỉ trả về JSON thuần với schema:
            {"translatedText": string, "register": string|null, "naturalnessNote": string|null}
            """
            userContent = "Câu tiếng Việt:\n\(text)"
        }

        let (payload, usedModel) = try await performJSONPrompt(
            GeminiSentenceDTO.self,
            systemInstruction: systemPrompt,
            userPrompt: userContent,
            modelID: modelID,
            reason: "sentence"
        )
        let clean = payload.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }

        return SentenceTranslationResult(
            translatedText: clean,
            naturalnessNote: payload.naturalnessNote?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            register: payload.register?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            source: TranslationEngineSource.from(modelID: usedModel),
            modelID: usedModel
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

        let systemPrompt = """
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
        """
        let userContent = """
        Mẫu ngữ pháp: \(entry.pattern) (Kana: \(entry.patternKana))
        Meaning gốc: \(VocabEntry.stripEnglishMarker(entry.shortMeaningVi))
        Formation gốc: \(entry.formation)
        Explanation gốc: \(VocabEntry.stripEnglishMarker(entry.explanationVi))
        Notes gốc: \(VocabEntry.stripEnglishMarker(entry.notesVi))
        Ví dụ (\(examples.count)):
        \(exampleLines.isEmpty ? "(Không có)" : exampleLines)
        """

        let (payload, usedModel) = try await performJSONPrompt(
            GeminiGrammarPayload.self,
            systemInstruction: systemPrompt,
            userPrompt: userContent,
            modelID: modelID,
            reason: "grammar"
        )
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
            engineSource: TranslationEngineSource.from(modelID: usedModel),
            modelID: usedModel
        )
    }

    public func generateVocabExamples(
        entry: VocabEntry,
        count: Int = 3,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> [GeneratedVocabExample] {
        let clampedCount = min(max(1, count), 5)
        let systemPrompt = """
        Tạo \(clampedCount) câu ví dụ tiếng Nhật tự nhiên, hữu ích cho người học sử dụng từ vựng dưới đây (kèm cách đọc Hiragana đầy đủ và nghĩa tiếng Việt tự nhiên).
        Chỉ trả về JSON thuần:
        {"examples": [{"japanese": string, "reading": string, "vietnamese": string}]}
        """
        let userContent = "Từ vựng: \(entry.headword) (\(entry.reading)) — Nghĩa: \(entry.cleanPrimaryGlossVi)"

        let (envelope, _) = try await performJSONPrompt(
            GeminiExamplesDTO.self,
            systemInstruction: systemPrompt,
            userPrompt: userContent,
            modelID: modelID,
            reason: "examples"
        )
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
        let systemPrompt = """
        Dịch ngắn gọn, chuẩn xác nghĩa từ điển tiếng Anh sau sang tiếng Việt cho từ tiếng Nhật "\(headword)".
        Chỉ trả về JSON thuần: {"meaningVi": string}
        """
        let userContent = "Nội dung gốc: \(englishText)"
        let (payload, _) = try await performJSONPrompt(
            GeminiGlossDTO.self,
            systemInstruction: systemPrompt,
            userPrompt: userContent,
            modelID: modelID,
            reason: "gloss"
        )
        let clean = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }
        return clean
    }

    public func translateExampleSentence(
        jpText: String,
        englishText: String,
        modelID: String = GeminiConfigStore.defaultModel
    ) async throws -> String {
        let systemPrompt = """
        Dịch câu ví dụ tiếng Nhật sau sang tiếng Việt tự nhiên, dựa trên ngữ cảnh Nhật + bản dịch tiếng Anh tham khảo.
        Chỉ trả về JSON thuần: {"meaningVi": string}
        """
        let userContent = """
        Tiếng Nhật: \(jpText)
        Tiếng Anh: \(VocabEntry.stripEnglishMarker(englishText))
        """
        let (payload, _) = try await performJSONPrompt(
            GeminiGlossDTO.self,
            systemInstruction: systemPrompt,
            userPrompt: userContent,
            modelID: modelID,
            reason: "examples"
        )
        let clean = payload.meaningVi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw GeminiClientError.emptyResponse }
        return clean
    }

    public func testConnection(modelID: String = GeminiConfigStore.defaultModel) async -> (isSuccess: Bool, message: String) {
        guard configStore.isConfigured else {
            return (false, "Chưa nhập khoá API Google AI Studio hoặc Proxy URL hợp lệ.")
        }
        let requested = GeminiConfigStore.normalizeModelID(modelID)
        do {
            let (result, resolvedModel) = try await performJSONPrompt(
                GeminiPingDTO.self,
                systemInstruction: "Trả lời duy nhất JSON: {\"ok\": true}",
                userPrompt: "ping",
                modelID: requested,
                reason: "testConnection"
            )
            if result.ok {
                if resolvedModel != requested && !requested.isEmpty {
                    return (true, "Đã tự động chuyển sang \(resolvedModel) • Kết nối tốt")
                }
                return (true, "Đã kết nối • \(resolvedModel)")
            }
            return (false, "Phản hồi không hợp lệ từ \(resolvedModel).")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Self-Healing Transport & JSON Decoding

    private func performJSONPrompt<T: Decodable>(
        _ type: T.Type,
        systemInstruction: String,
        userPrompt: String,
        modelID: String,
        reason: String
    ) async throws -> (value: T, resolvedModelID: String) {
        let cleaned = GeminiConfigStore.normalizeModelID(modelID)
        let activeModel = cleaned.isEmpty ? configStore.resolvedModelID(for: .fast) : cleaned
        guard configStore.isConfigured else { throw GeminiClientError.notConfigured }

        let initialProfile = profileStore.profile(for: activeModel)
        return try await executeGenerateContent(
            type,
            systemInstruction: systemInstruction,
            userPrompt: userPrompt,
            modelID: activeModel,
            profile: initialProfile,
            reason: reason,
            didRetry404: false,
            didRetry400: false
        )
    }

    private func executeGenerateContent<T: Decodable>(
        _ type: T.Type,
        systemInstruction: String,
        userPrompt: String,
        modelID: String,
        profile: ModelCapabilityProfile,
        reason: String,
        didRetry404: Bool,
        didRetry400: Bool
    ) async throws -> (value: T, resolvedModelID: String) {
        guard let url = configStore.endpointURL(for: modelID) else {
            throw GeminiClientError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let key = configStore.apiKey
        if !key.isEmpty {
            // Strictly pass API key via HTTP header — never in URL query string.
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        if !configStore.proxyURLString.isEmpty {
            request.setValue(modelID, forHTTPHeaderField: "X-Kotonou-Model")
        }

        let sysInstructionObj: GeminiContent?
        let userText: String
        if profile.supportsSystemInstruction && !systemInstruction.isEmpty {
            sysInstructionObj = GeminiContent(role: nil, parts: [GeminiPart(text: systemInstruction)])
            userText = userPrompt
        } else {
            sysInstructionObj = nil
            userText = systemInstruction.isEmpty ? userPrompt : "\(systemInstruction)\n\n\(userPrompt)"
        }

        let generationConfig: GeminiGenerationConfig?
        if profile.supportsGenerationConfig {
            generationConfig = GeminiGenerationConfig(
                responseMimeType: profile.supportsJSONMimeType ? "application/json" : nil,
                temperature: 0.2,
                thinkingConfig: profile.supportsThinkingBudgetZero ? GeminiThinkingConfig(thinkingBudget: 0) : nil
            )
        } else {
            generationConfig = nil
        }

        let body = GeminiGenerateRequest(
            systemInstruction: sysInstructionObj,
            contents: [GeminiContent(role: "user", parts: [GeminiPart(text: userText)])],
            generationConfig: generationConfig
        )
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await SecureNetworkSession.validatedData(for: request, using: session)
        } catch SecureNetworkError.responseTooLarge {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=-2 prompt=0 output=0 thoughts=0 cached=false")
            throw GeminiClientError.responseTooLarge
        } catch SecureNetworkError.nonHTTPResponse {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=0 prompt=0 output=0 thoughts=0 cached=false")
            throw GeminiClientError.emptyResponse
        } catch {
            // Zero retry on network errors / timeouts to preserve quota and fail over immediately.
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=-1 prompt=0 output=0 thoughts=0 cached=false")
            throw error
        }

        // Self-healing HTTP 404: refresh catalog once (cooldown-guarded) and migrate to successor model.
        if http.statusCode == 404 {
            if !didRetry404, let catalogService {
                let tier = GeminiModelTier.inferred(from: modelID)
                if let snapshot = await catalogService.refreshForNotFoundRecovery() {
                    let successor = GeminiModelCatalogService.resolveModelID(for: tier, from: snapshot.models)
                    if !successor.isEmpty && successor != modelID && snapshot.models.contains(where: { $0.id == successor }) {
                        configStore.setResolvedModelID(successor, for: tier)
                        Self.usageLogger.notice("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=404 migrated=\(successor, privacy: .public)")
                        let nextProfile = profileStore.profile(for: successor)
                        return try await executeGenerateContent(
                            type,
                            systemInstruction: systemInstruction,
                            userPrompt: userPrompt,
                            modelID: successor,
                            profile: nextProfile,
                            reason: reason,
                            didRetry404: true,
                            didRetry400: didRetry400
                        )
                    }
                }
            }
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=404 prompt=0 output=0 thoughts=0 cached=false")
            throw GeminiClientError.modelNotFound(modelID)
        }

        // Self-healing HTTP 400: downgrade ONLY rejected capability fields, persist profile, retry at most once.
        if http.statusCode == 400 && !didRetry400 {
            let errorBody = String(data: data, encoding: .utf8) ?? ""
            if let downgraded = profile.downgraded(forErrorBody: errorBody, modelID: modelID) {
                profileStore.save(downgraded, for: modelID)
                Self.usageLogger.notice("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=400 downgradedProfile=true")
                return try await executeGenerateContent(
                    type,
                    systemInstruction: systemInstruction,
                    userPrompt: userPrompt,
                    modelID: modelID,
                    profile: downgraded,
                    reason: reason,
                    didRetry404: didRetry404,
                    didRetry400: true
                )
            }
        }

        // Strict quota preservation: zero retries on 401/403, 429, 500, 503, or unhandled 4xx.
        guard (200...299).contains(http.statusCode) else {
            Self.usageLogger.error("[\(reason, privacy: .public)] model=\(modelID, privacy: .public) status=\(http.statusCode) prompt=0 output=0 thoughts=0 cached=false")
            if http.statusCode == 401 || http.statusCode == 403 {
                throw GeminiClientError.unauthorized(http.statusCode)
            }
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
            return (try JSONDecoder().decode(T.self, from: jsonData), modelID)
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
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let generationConfig: GeminiGenerationConfig?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let systemInstruction {
            try container.encode(systemInstruction, forKey: .systemInstruction)
        }
        try container.encode(contents, forKey: .contents)
        if let generationConfig {
            try container.encode(generationConfig, forKey: .generationConfig)
        }
    }

    enum CodingKeys: String, CodingKey {
        case systemInstruction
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

private struct GeminiThinkingConfig: Encodable {
    let thinkingBudget: Int
}

private struct GeminiGenerationConfig: Encodable {
    let responseMimeType: String?
    let temperature: Double
    let thinkingConfig: GeminiThinkingConfig?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let responseMimeType {
            try container.encode(responseMimeType, forKey: .responseMimeType)
        }
        try container.encode(temperature, forKey: .temperature)
        if let thinkingConfig {
            try container.encode(thinkingConfig, forKey: .thinkingConfig)
        }
    }

    enum CodingKeys: String, CodingKey {
        case responseMimeType
        case temperature
        case thinkingConfig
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
