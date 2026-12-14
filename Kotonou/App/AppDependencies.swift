import Foundation
import Observation

/// Central dependency container injected into the SwiftUI environment.
@MainActor
@Observable
public final class AppDependencies {
    public let database: DictionaryDatabase?
    public let databaseErrorMessage: String?
    public let speechService: SpeechService
    public let ocrService: OCRService
    public let voiceInputService: VoiceInputService
    public let supabaseSyncService: SupabaseSyncService
    public let sentenceTokenizerService: SentenceTokenizerService
    public let searchHistoryStore: SearchHistoryStore
    public var pendingSelection: DictionarySelection?
    public var requestedTab: SearchFilterTab?
    public var requestedSearchQuery: String?
    public var requestedHandwritingTrigger: Int = 0
    public var requestedReviewTrigger: Int = 0
    public var playAudioTrigger: Int = 0
    public var toggleBookmarkTrigger: Int = 0

    private var cachedRecognizer: KanjiHandwritingRecognizer?
    private var recognizerLoadTask: Task<KanjiHandwritingRecognizer?, Never>?

    #if os(macOS)
    public private(set) var hotKeyManager: HotKeyManager?
    #endif

    public init(
        database: DictionaryDatabase?,
        speechService: SpeechService,
        ocrService: OCRService = OCRService(),
        voiceInputService: VoiceInputService = VoiceInputService(),
        supabaseSyncService: SupabaseSyncService = SupabaseSyncService(),
        searchHistoryStore: SearchHistoryStore? = nil,
        databaseErrorMessage: String? = nil
    ) {
        self.database = database
        self.speechService = speechService
        self.ocrService = ocrService
        self.voiceInputService = voiceInputService
        self.supabaseSyncService = supabaseSyncService
        self.sentenceTokenizerService = SentenceTokenizerService(database: database)
        self.searchHistoryStore = searchHistoryStore ?? SearchHistoryStore()
        self.databaseErrorMessage = databaseErrorMessage
    }

    public convenience init() {
        let speech = SpeechService()
        let ocr = OCRService()
        let voice = VoiceInputService()
        let sync = SupabaseSyncService()
        do {
            let db = try DictionaryDatabase.openBundled()
            self.init(
                database: db,
                speechService: speech,
                ocrService: ocr,
                voiceInputService: voice,
                supabaseSyncService: sync,
                databaseErrorMessage: nil
            )
        } catch {
            self.init(
                database: nil,
                speechService: speech,
                ocrService: ocr,
                voiceInputService: voice,
                supabaseSyncService: sync,
                databaseErrorMessage: error.localizedDescription
            )
        }

        #if os(macOS)
        let manager = HotKeyManager {
            HotKeyManager.toggleMenuBarExtraPopover()
        }
        manager.registerQuickLookupHotKey()
        self.hotKeyManager = manager
        #endif
    }

    /// Lazy-loads and caches `KanjiHandwritingRecognizer` once on a background task.
    public func handwritingRecognizer() async -> KanjiHandwritingRecognizer? {
        if let cachedRecognizer {
            return cachedRecognizer
        }
        if let recognizerLoadTask {
            return await recognizerLoadTask.value
        }
        guard let database else { return nil }
        let task = Task<KanjiHandwritingRecognizer?, Never> {
            try? await KanjiHandwritingRecognizer.load(from: database)
        }
        recognizerLoadTask = task
        let loaded = await task.value
        cachedRecognizer = loaded
        recognizerLoadTask = nil
        return loaded
    }
}
