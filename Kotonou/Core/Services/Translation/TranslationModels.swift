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

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Tự động"
        case .appleIntelligence: return "Apple Intelligence"
        case .googleOnline: return "Google Translate"
        case .appleOffline: return "Apple Offline"
        case .geminiFlashLite: return "Gemini 3.5 Flash-Lite"
        case .geminiFlash: return "Gemini 3.8 Flash"
        case .gemma4: return "Gemma 4"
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
        case .gemma4: return "Google AI • Mở"
        }
    }

    public var shortPickerLabel: String {
        switch self {
        case .auto: return "Tự động"
        case .appleIntelligence: return "Apple AI"
        case .googleOnline: return "Google"
        case .appleOffline: return "Apple Offline"
        case .geminiFlashLite: return "Flash-Lite"
        case .geminiFlash: return "Gemini 3.8"
        case .gemma4: return "Gemma 4"
        }
    }

    public var systemImage: String {
        switch self {
        case .auto: return "wand.and.stars"
        case .appleIntelligence: return "cpu"
        case .googleOnline: return "globe"
        case .appleOffline: return "iphone"
        case .geminiFlashLite, .geminiFlash, .gemma4: return "sparkles"
        }
    }

    public var isCloudAI: Bool {
        switch self {
        case .geminiFlashLite, .geminiFlash, .gemma4:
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

    public var defaultCloudModelID: String? {
        switch self {
        case .geminiFlashLite: return "gemini-3.5-flash-lite"
        case .geminiFlash: return "gemini-3.8-flash"
        case .gemma4: return "gemma-4-31b-it"
        default: return nil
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
        case .geminiFlashLite: return "Gemini 3.5 Flash-Lite"
        case .geminiFlash: return "Gemini 3.8 Flash"
        case .gemma4: return "Gemma 4"
        case .customCloudAI: return "Google AI"
        case .googleOnline: return "Google Online"
        case .appleOffline: return "Apple Offline"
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
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "gemini-3.5-flash-lite" {
            return .geminiFlashLite
        }
        if lower == "gemini-3.8-flash" {
            return .geminiFlash
        }
        if lower.contains("gemma") {
            return .gemma4
        }
        return .customCloudAI
    }
}

public struct SentenceTranslationResult: Codable, Sendable, Equatable {
    public let translatedText: String
    public let naturalnessNote: String?
    public let register: String?
    public let source: TranslationEngineSource

    public init(
        translatedText: String,
        naturalnessNote: String? = nil,
        register: String? = nil,
        source: TranslationEngineSource
    ) {
        self.translatedText = translatedText
        self.naturalnessNote = naturalnessNote
        self.register = register
        self.source = source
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
