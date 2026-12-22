import Foundation

public enum ProviderAvailability: Sendable, Equatable {
    case available
    case unavailable(reason: String)
    case requiresOfflineBridge(reason: String)
}

/// Modular provider abstraction so new local or cloud translation engines can plug into
/// `TranslationRouter` without modifying router orchestration logic.
public protocol TranslationProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var isFreeUnlimited: Bool { get }
    var requiresAPIKey: Bool { get }

    func availability() async -> ProviderAvailability
    func translateSentence(text: String, direction: TranslateDirection, modelID: String?) async throws -> SentenceTranslationResult
    func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String?) async throws -> CachedGrammarTranslation
    func translateExampleSentence(jpText: String, englishText: String, modelID: String?) async throws -> (text: String, source: TranslationEngineSource)
}

public extension TranslationProvider {
    static var appleIntelligenceID: String { "apple-intelligence" }
    static var googleOnlineID: String { "google-online" }
    static var appleOfflineID: String { "apple-offline" }
    static var googleAIID: String { "google-ai" }
}

/// Shared EN -> VI grammar batch field extraction/reassembly used by both `GoogleOnlineTranslationProvider`
/// and `TranslationCoordinator` so there is a single source of truth.
public enum GrammarBatchFieldExtractor: Sendable {
    public struct Plan: Sendable {
        public let fieldKeys: [String]
        public let textsToTranslate: [String]
        public let defaultShortVi: String
        public let defaultFormationVi: String
        public let defaultExplanationVi: String
        public let defaultNotesVi: String
    }

    public static func makePlan(entry: GrammarEntry, examples: [ExampleSentence]) -> Plan {
        var fieldKeys: [String] = []
        var textsToTranslate: [String] = []

        func enqueue(_ key: String, _ raw: String, forceInclude: Bool = false) {
            let clean = VocabEntry.stripEnglishMarker(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            if forceInclude
                || (kIsFormation(key) && GrammarTranslationService.formationHasEnglishTokens(raw))
                || GrammarTranslationService.isPredominantlyEnglish(raw) {
                fieldKeys.append(key)
                textsToTranslate.append(clean)
            }
        }

        func kIsFormation(_ key: String) -> Bool { key == "formation" }

        enqueue("short", entry.shortMeaningVi)
        enqueue("formation", entry.formation, forceInclude: GrammarTranslationService.formationHasEnglishTokens(entry.formation))
        enqueue("exp", entry.explanationVi)
        enqueue("notes", entry.notesVi)
        for ex in examples {
            enqueue("ex:\(ex.id)", ex.viText)
        }

        return Plan(
            fieldKeys: fieldKeys,
            textsToTranslate: textsToTranslate,
            defaultShortVi: VocabEntry.stripEnglishMarker(entry.shortMeaningVi).trimmingCharacters(in: .whitespacesAndNewlines),
            defaultFormationVi: entry.formation.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultExplanationVi: VocabEntry.stripEnglishMarker(entry.explanationVi).trimmingCharacters(in: .whitespacesAndNewlines),
            defaultNotesVi: VocabEntry.stripEnglishMarker(entry.notesVi).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public static func buildResult(
        plan: Plan,
        translated: [String],
        engineSource: TranslationEngineSource = .googleOnline
    ) -> CachedGrammarTranslation {
        var shortVi = plan.defaultShortVi
        var formVi = plan.defaultFormationVi
        var expVi = plan.defaultExplanationVi
        var notesVi = plan.defaultNotesVi
        var exMap: [Int64: String] = [:]

        for (idx, key) in plan.fieldKeys.enumerated() where idx < translated.count {
            let val = translated[idx]
            if key == "short" {
                shortVi = val
            } else if key == "formation" {
                formVi = val
            } else if key == "exp" {
                expVi = val
            } else if key == "notes" {
                notesVi = val
            } else if key.hasPrefix("ex:"), let exID = Int64(key.dropFirst(3)) {
                exMap[exID] = val
            }
        }

        return CachedGrammarTranslation(
            shortMeaningVi: shortVi,
            explanationVi: expVi,
            notesVi: notesVi,
            exampleViByID: exMap,
            formationVi: formVi,
            engineSource: engineSource
        )
    }
}

// MARK: - Concrete Provider Adapters

public struct AppleIntelligenceTranslationProvider: TranslationProvider {
    public let id = "apple-intelligence"
    public let displayName = "Apple Intelligence"
    public let isFreeUnlimited = true
    public let requiresAPIKey = false

    private let client: any AppleFoundationTranslating

    public init(client: any AppleFoundationTranslating) {
        self.client = client
    }

    public func availability() async -> ProviderAvailability {
        if client.isAvailable {
            return .available
        }
        return .unavailable(reason: client.unavailabilityReason ?? "Apple Intelligence chưa sẵn sàng trên thiết bị.")
    }

    public func translateSentence(text: String, direction: TranslateDirection, modelID: String?) async throws -> SentenceTranslationResult {
        try await client.translateSentence(text: text, direction: direction)
    }

    public func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String?) async throws -> CachedGrammarTranslation {
        try await client.translateGrammarFull(entry: entry, examples: examples)
    }

    public func translateExampleSentence(jpText: String, englishText: String, modelID: String?) async throws -> (text: String, source: TranslationEngineSource) {
        let text = try await client.translateExampleSentence(jpText: jpText, englishText: englishText)
        return (text, .appleIntelligence)
    }
}

public struct GoogleOnlineTranslationProvider: TranslationProvider {
    public let id = "google-online"
    public let displayName = "Google Translate"
    public let isFreeUnlimited = true
    public let requiresAPIKey = false

    private let client: any GoogleTranslating
    private let reachability: any NetworkConnectivityProviding

    public init(client: any GoogleTranslating, reachability: any NetworkConnectivityProviding) {
        self.client = client
        self.reachability = reachability
    }

    public func availability() async -> ProviderAvailability {
        let online = await reachability.currentIsConnected()
        return online ? .available : .unavailable(reason: "Không có kết nối mạng để dùng Google Translate.")
    }

    public func translateSentence(text: String, direction: TranslateDirection, modelID: String?) async throws -> SentenceTranslationResult {
        let out = try await client.translate(text: text, source: direction.sourceCode, target: direction.targetCode)
        return SentenceTranslationResult(translatedText: out, source: .googleOnline)
    }

    public func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String?) async throws -> CachedGrammarTranslation {
        let plan = GrammarBatchFieldExtractor.makePlan(entry: entry, examples: examples)
        let translated = plan.textsToTranslate.isEmpty
            ? []
            : try await client.translateBatch(texts: plan.textsToTranslate, source: "en", target: "vi")
        return GrammarBatchFieldExtractor.buildResult(plan: plan, translated: translated, engineSource: .googleOnline)
    }

    public func translateExampleSentence(jpText: String, englishText: String, modelID: String?) async throws -> (text: String, source: TranslationEngineSource) {
        let vi = try await client.translate(text: englishText, source: "en", target: "vi")
        return (vi, .googleOnline)
    }
}

public struct AppleOfflineTranslationProvider: TranslationProvider {
    public let id = "apple-offline"
    public let displayName = "Apple Offline"
    public let isFreeUnlimited = true
    public let requiresAPIKey = false

    public init() {}

    public func availability() async -> ProviderAvailability {
        .requiresOfflineBridge(reason: "Đang sử dụng Apple Offline trên thiết bị.")
    }

    public func translateSentence(text: String, direction: TranslateDirection, modelID: String?) async throws -> SentenceTranslationResult {
        throw AppleFoundationClientError.unavailable("Đang sử dụng Apple Offline trên thiết bị.")
    }

    public func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String?) async throws -> CachedGrammarTranslation {
        throw AppleFoundationClientError.unavailable("Đang sử dụng Apple Offline trên thiết bị.")
    }

    public func translateExampleSentence(jpText: String, englishText: String, modelID: String?) async throws -> (text: String, source: TranslationEngineSource) {
        throw AppleFoundationClientError.unavailable("Đang sử dụng Apple Offline trên thiết bị.")
    }
}

public struct GoogleAITranslationProvider: TranslationProvider {
    public let id = "google-ai"
    public let displayName = "Google AI"
    public let isFreeUnlimited = false
    public let requiresAPIKey = true

    private let client: any GeminiTranslating
    private let configStore: GeminiConfigStore
    private let reachability: any NetworkConnectivityProviding

    public init(
        client: any GeminiTranslating,
        configStore: GeminiConfigStore,
        reachability: any NetworkConnectivityProviding
    ) {
        self.client = client
        self.configStore = configStore
        self.reachability = reachability
    }

    public func availability() async -> ProviderAvailability {
        guard client.isConfigured else {
            return .unavailable(reason: "Chưa nhập khoá API Google AI Studio trong Cài đặt.")
        }
        guard await reachability.currentIsConnected() else {
            return .unavailable(reason: "Không có kết nối mạng để gọi Google AI.")
        }
        return .available
    }

    public func translateSentence(text: String, direction: TranslateDirection, modelID: String?) async throws -> SentenceTranslationResult {
        let resolved = modelID ?? configStore.resolvedModelID(for: .fast)
        return try await client.translateSentence(text: text, direction: direction, modelID: resolved)
    }

    public func translateGrammarFull(entry: GrammarEntry, examples: [ExampleSentence], modelID: String?) async throws -> CachedGrammarTranslation {
        let resolved = modelID ?? configStore.resolvedModelID(for: .fast)
        return try await client.translateGrammarFull(entry: entry, examples: examples, modelID: resolved)
    }

    public func translateExampleSentence(jpText: String, englishText: String, modelID: String?) async throws -> (text: String, source: TranslationEngineSource) {
        let resolved = modelID ?? configStore.resolvedModelID(for: .fast)
        let vi = try await client.translateExampleSentence(jpText: jpText, englishText: englishText, modelID: resolved)
        return (vi, TranslationEngineSource.from(modelID: resolved))
    }
}

// MARK: - Provider Registry

public struct TranslationProviderRegistry: Sendable {
    private var providersByID: [String: any TranslationProvider]

    public init(providers: [any TranslationProvider] = []) {
        var map: [String: any TranslationProvider] = [:]
        for p in providers {
            map[p.id] = p
        }
        self.providersByID = map
    }

    public mutating func register(_ provider: any TranslationProvider) {
        providersByID[provider.id] = provider
    }

    public func provider(id: String) -> (any TranslationProvider)? {
        providersByID[id]
    }

    public func provider(for preference: TranslationEnginePreference) -> (any TranslationProvider)? {
        switch preference {
        case .auto:
            return nil
        case .appleIntelligence:
            return providersByID["apple-intelligence"]
        case .googleOnline:
            return providersByID["google-online"]
        case .appleOffline:
            return providersByID["apple-offline"]
        case .geminiFlashLite, .geminiFlash, .gemma4, .customModel:
            return providersByID["google-ai"]
        }
    }

    public var allProviders: [any TranslationProvider] {
        Array(providersByID.values)
    }
}
