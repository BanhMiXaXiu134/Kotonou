import Foundation

public enum TranslateDirection: String, CaseIterable, Identifiable, Sendable {
    case jaToVi = "ja-vi"
    case viToJa = "vi-ja"

    public var id: String { rawValue }

    public var sourceCode: String {
        self == .jaToVi ? "ja" : "vi"
    }

    public var targetCode: String {
        self == .jaToVi ? "vi" : "ja"
    }

    public var sourceLabel: String {
        self == .jaToVi ? "Tiếng Nhật" : "Tiếng Việt"
    }

    public var targetLabel: String {
        self == .jaToVi ? "Tiếng Việt" : "Tiếng Nhật"
    }

    public var toggled: TranslateDirection {
        self == .jaToVi ? .viToJa : .jaToVi
    }
}

public enum TranslationEnginePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case appleIntelligence
    case googleOnline
    case appleOffline
    case geminiFlashLite
    case geminiFlash
    case gemma4
    case customModel

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Tự động"
        case .appleIntelligence: return "Apple Intelligence"
        case .googleOnline: return "Google Translate"
        case .appleOffline: return "Apple Offline"
        case .geminiFlashLite: return "AI Nhanh"
        case .geminiFlash: return "AI Chuyên sâu"
        case .gemma4: return "Gemma"
        case .customModel: return "Model tuỳ chỉnh"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "Thông minh • Tự dự phòng"
        case .appleIntelligence: return "AI trên thiết bị • Miễn phí"
        case .googleOnline: return "Nhanh • Không giới hạn"
        case .appleOffline: return "Ngoại tuyến 100%"
        case .geminiFlashLite: return "Google AI • Siêu nhanh"
        case .geminiFlash: return "Google AI • Cân bằng"
        case .gemma4: return "Google AI • Mô hình mở"
        case .customModel: return "Google AI • Tự chọn"
        }
    }

    public var shortPickerLabel: String {
        switch self {
        case .auto: return "Tự động"
        case .appleIntelligence: return "Apple AI"
        case .googleOnline: return "Google"
        case .appleOffline: return "Apple Offline"
        case .geminiFlashLite: return "AI Nhanh"
        case .geminiFlash: return "AI Chuyên sâu"
        case .gemma4: return "Gemma"
        case .customModel: return "Tuỳ chỉnh"
        }
    }

    public var systemImage: String {
        switch self {
        case .auto: return "wand.and.stars"
        case .appleIntelligence: return "cpu"
        case .googleOnline: return "globe"
        case .appleOffline: return "iphone"
        case .geminiFlashLite, .geminiFlash, .gemma4, .customModel: return "sparkles"
        }
    }

    public var isCloudAI: Bool {
        switch self {
        case .geminiFlashLite, .geminiFlash, .gemma4, .customModel:
            return true
        case .auto, .appleIntelligence, .googleOnline, .appleOffline:
            return false
        }
    }

    public var isFreeUnlimited: Bool {
        switch self {
        case .appleIntelligence, .googleOnline, .appleOffline:
            return true
        default:
            return false
        }
    }

    public var tier: GeminiModelTier? {
        switch self {
        case .geminiFlashLite: return .fast
        case .geminiFlash: return .balanced
        case .gemma4: return .open
        default: return nil
        }
    }

    public var defaultCloudModelID: String? {
        tier?.defaultFallbackModelID
    }

    public func resolvedDisplayLabel(configStore: GeminiConfigStore) -> String {
        switch self {
        case .geminiFlashLite, .geminiFlash, .gemma4:
            return "\(title) (\(configStore.resolvedModelID(for: self)))"
        case .customModel:
            let resolved = configStore.resolvedModelID(for: .customModel)
            return "\(title) (\(resolved))"
        case .auto, .appleIntelligence, .googleOnline, .appleOffline:
            return title
        }
    }

    public var cacheTag: String {
        rawValue
    }

    public var engineSource: TranslationEngineSource {
        switch self {
        case .auto, .geminiFlashLite: return .geminiFlashLite
        case .appleIntelligence: return .appleIntelligence
        case .googleOnline: return .googleOnline
        case .appleOffline: return .appleOffline
        case .geminiFlash: return .geminiFlash
        case .gemma4: return .gemma4
        case .customModel: return .customCloudAI
        }
    }

    public static var freeEngines: [TranslationEnginePreference] {
        [.appleIntelligence, .googleOnline, .appleOffline]
    }

    public static var cloudAIEngines: [TranslationEnginePreference] {
        [.geminiFlashLite, .geminiFlash, .gemma4]
    }
}

public enum TranslationEngineSource: String, Codable, Sendable, Equatable {
    case cache
    case appleIntelligence
    case geminiFlashLite
    case geminiFlash
    case gemma4
    case customCloudAI
    case googleOnline
    case appleOffline

    public var badgeLabel: String {
        switch self {
        case .cache: return "Cache"
        case .appleIntelligence: return "Apple Intelligence"
        case .geminiFlashLite: return "AI Nhanh"
        case .geminiFlash: return "AI Chuyên sâu"
        case .gemma4: return "Gemma"
        case .customCloudAI: return "Google AI"
        case .googleOnline: return "Google Online"
        case .appleOffline: return "Apple Offline"
        }
    }

    public func badgeLabel(modelID: String?) -> String {
        guard isCloudAI, let modelID = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !modelID.isEmpty else {
            return badgeLabel
        }
        return "\(badgeLabel) (\(modelID))"
    }

    public var isCloudAI: Bool {
        switch self {
        case .geminiFlashLite, .geminiFlash, .gemma4, .customCloudAI:
            return true
        case .cache, .appleIntelligence, .googleOnline, .appleOffline:
            return false
        }
    }

    public var isAI: Bool {
        switch self {
        case .appleIntelligence, .geminiFlashLite, .geminiFlash, .gemma4, .customCloudAI:
            return true
        case .cache, .googleOnline, .appleOffline:
            return false
        }
    }

    public static func from(modelID: String) -> TranslationEngineSource {
        let lower = GeminiConfigStore.normalizeModelID(modelID).lowercased()
        if lower.contains("gemma") {
            return .gemma4
        }
        if lower.contains("flash-lite") || lower.contains("flash_lite") || lower.contains("lite") {
            return .geminiFlashLite
        }
        if lower.contains("flash") || lower.contains("pro") {
            return .geminiFlash
        }
        return .customCloudAI
    }
}

public struct SentenceTranslationResult: Codable, Sendable, Equatable {
    public let translatedText: String
    public let naturalnessNote: String?
    public let register: String?
    public let source: TranslationEngineSource
    public let modelID: String?

    public init(
        translatedText: String,
        naturalnessNote: String? = nil,
        register: String? = nil,
        source: TranslationEngineSource,
        modelID: String? = nil
    ) {
        self.translatedText = translatedText
        self.naturalnessNote = naturalnessNote
        self.register = register
        self.source = source
        self.modelID = modelID
    }
}

public struct GeneratedVocabExample: Codable, Sendable, Equatable, Identifiable {
    public let japanese: String
    public let reading: String
    public let vietnamese: String

    public var id: String { japanese }

    public init(japanese: String, reading: String, vietnamese: String) {
        self.japanese = japanese
        self.reading = reading
        self.vietnamese = vietnamese
    }
}

public enum TranslationRouteOutcome<Value: Sendable>: Sendable {
    case resolved(Value, source: TranslationEngineSource)
    case requiresOfflineBridge(reason: String)
    case failed(reason: String, canFallbackToFree: Bool)
}

public struct GeminiGrammarPayload: Codable, Sendable, Equatable {
    public let meaningVi: String
    public let formationVi: String
    public let explanationVi: String
    public let usageNotesVi: String
    public let examplesVi: [String]

    public init(
        meaningVi: String,
        formationVi: String,
        explanationVi: String,
        usageNotesVi: String,
        examplesVi: [String]
    ) {
        self.meaningVi = meaningVi
        self.formationVi = formationVi
        self.explanationVi = explanationVi
        self.usageNotesVi = usageNotesVi
        self.examplesVi = examplesVi
    }
}
