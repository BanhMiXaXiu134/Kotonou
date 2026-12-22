import Foundation
import Observation
import OSLog
import SwiftData

/// Central dependency container injected into the SwiftUI environment.
@MainActor
@Observable
public final class AppDependencies {
    public enum BootState: Equatable, Sendable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    private static let logger = Logger(subsystem: "com.kotonou.app", category: "Boot")

    public private(set) var database: DictionaryDatabase?
    public private(set) var databaseErrorMessage: String?
    public private(set) var bootState: BootState = .idle

    public var isReady: Bool {
        bootState == .ready
    }

    public let speechService: SpeechService
    public let ocrService: OCRService
    public let voiceInputService: VoiceInputService
    public let supabaseSyncService: SupabaseSyncService
    public private(set) var sentenceTokenizerService: SentenceTokenizerService
    public let searchHistoryStore: SearchHistoryStore
    public let dailyKanjiStore: DailyKanjiStore
    public let handwritingEngine: HandwritingRecognitionEngine
    public let studyNotificationManager: StudyNotificationManager
    public let islandToastManager = KotoIslandToastManager()
    public let studyPinManager = StudyPinLiveActivityManager()
    public let networkMonitor: NetworkReachabilityMonitor
    public let translationCache: TranslationCacheService
    public let geminiConfigStore: GeminiConfigStore
    public let geminiCatalogService: GeminiModelCatalogService
    public let geminiClient: GeminiTranslationClient
    public let googleTranslateClient: GoogleTranslateClient
    public let appleFoundationClient: AppleFoundationTranslationClient
    public let translationRouter: TranslationRouter
    public var pendingSelection: DictionarySelection?
    public var pendingNotificationDeepLink: StudyNotificationDeepLink?
    public var pendingStudyPinDeepLink: StudyPinDeepLink?
    public var requestedTab: SearchFilterTab?
    public var requestedSearchQuery: String?
    public var requestedHandwritingTrigger: Int = 0
    public var requestedReviewTrigger: Int = 0
    public var playAudioTrigger: Int = 0
    public var toggleBookmarkTrigger: Int = 0

    public var hasPendingDeepLink: Bool {
        pendingSelection != nil
            || pendingNotificationDeepLink != nil
            || pendingStudyPinDeepLink != nil
            || requestedSearchQuery != nil
            || requestedReviewTrigger > 0
            || requestedHandwritingTrigger > 0
    }

    private var cachedRecognizer: KanjiHandwritingRecognizer?
    private var recognizerLoadTask: Task<KanjiHandwritingRecognizer?, Never>?
    private var didWarmSecondaryServices = false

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
        self.dailyKanjiStore = DailyKanjiStore()
        self.handwritingEngine = HandwritingRecognitionEngine()
        self.studyNotificationManager = StudyNotificationManager()
        let netMonitor = NetworkReachabilityMonitor()
        let tCache = TranslationCacheService()
        let gConfig = GeminiConfigStore()
        let gCatalog = GeminiModelCatalogService(configStore: gConfig)
        let gClient = GeminiTranslationClient(configStore: gConfig, catalogService: gCatalog)
        let googleClient = GoogleTranslateClient.shared
        let appleClient = AppleFoundationTranslationClient()
        let router = TranslationRouter(
            cache: tCache,
            gemini: gClient,
            google: googleClient,
            appleFoundation: appleClient,
            configStore: gConfig,
            reachability: netMonitor
        )
        self.networkMonitor = netMonitor
        self.translationCache = tCache
        self.geminiConfigStore = gConfig
        self.geminiCatalogService = gCatalog
        self.geminiClient = gClient
        self.googleTranslateClient = googleClient
        self.appleFoundationClient = appleClient
        self.translationRouter = router
        TranslationCoordinator.shared.translationRouter = router
        self.databaseErrorMessage = databaseErrorMessage
        if database != nil {
            self.bootState = .ready
        } else if let databaseErrorMessage {
            self.bootState = .failed(databaseErrorMessage)
        } else {
            self.bootState = .idle
        }
    }

    public convenience init() {
        let speech = SpeechService(autoWarmUp: false)
        let ocr = OCRService()
        let voice = VoiceInputService()
        let sync = SupabaseSyncService()
        let history = SearchHistoryStore()
        self.init(
            database: nil,
            speechService: speech,
            ocrService: ocr,
            voiceInputService: voice,
            supabaseSyncService: sync,
            searchHistoryStore: history,
            databaseErrorMessage: nil
        )

        #if os(macOS)
        let manager = HotKeyManager {
            HotKeyManager.toggleMenuBarExtraPopover()
        }
        manager.registerQuickLookupHotKey()
        self.hotKeyManager = manager
        #endif
    }

    /// Concurrently opens the 4-connection read-only `DictionaryDatabase` pool and loads
    /// `SearchHistoryStore` off `@MainActor`.
    public func bootstrap() async {
        switch bootState {
        case .idle, .failed:
            break
        case .loading, .ready:
            return
        }

        bootState = .loading
        Self.logger.info("start")

        async let dbResult: Result<DictionaryDatabase, Error> = Task.detached(priority: .userInitiated) {
            Result { try DictionaryDatabase.openBundled() }
        }.value
        async let historyLoad: Void = searchHistoryStore.loadFromDiskAsync()

        let resolvedDB = await dbResult
        if case .success = resolvedDB {
            Self.logger.info("dbReady")
        }
        _ = await historyLoad
        Self.logger.info("historyReady")

        switch resolvedDB {
        case .success(let db):
            self.database = db
            self.sentenceTokenizerService = SentenceTokenizerService(database: db)
            self.databaseErrorMessage = nil
            self.bootState = .ready
            Self.logger.info("allCriticalReady")
        case .failure(let error):
            let message = error.localizedDescription
            self.databaseErrorMessage = message
            self.bootState = .failed(message)
            Self.logger.error("bootFailed(\(message, privacy: .public))")
        }
    }

    /// Structured warmup of secondary services after critical stores are ready.
    public func warmUpSecondaryServices(modelContext: ModelContext) async {
        guard bootState == .ready, !didWarmSecondaryServices else { return }
        didWarmSecondaryServices = true

        speechService.warmUp()
        TranslationCoordinator.shared.warmUpAvailability()
        UserDataStore.ensureDefaultNotebookIfNeeded(in: modelContext)
        WidgetSummaryStore.syncFromContext(modelContext)

        await translationCache.migrateLegacyCachesIfNeeded()
        await searchHistoryStore.migrateLegacyQueriesIfNeeded(
            modelContext: modelContext,
            database: database
        )

        guard !Task.isCancelled else { return }
        let dbSnapshot = database
        let engine = handwritingEngine
        async let engineWarmup: Bool = engine.warmUp(database: dbSnapshot)
        await supabaseSyncService.syncDelta(context: modelContext)
        _ = await engineWarmup
        if cachedRecognizer == nil {
            cachedRecognizer = await engine.currentRecognizer()
        }
    }

    /// Lazy-loads and shares the single `KanjiHandwritingRecognizer` instance managed by `handwritingEngine`.
    public func handwritingRecognizer() async -> KanjiHandwritingRecognizer? {
        if let cachedRecognizer {
            return cachedRecognizer
        }
        if let existing = await handwritingEngine.currentRecognizer() {
            cachedRecognizer = existing
            return existing
        }
        if let recognizerLoadTask {
            return await recognizerLoadTask.value
        }
        guard let database else { return nil }
        let db = database
        let engine = handwritingEngine
        let task = Task<KanjiHandwritingRecognizer?, Never> {
            _ = await engine.warmUp(database: db)
            return await engine.currentRecognizer()
        }
        recognizerLoadTask = task
        let loaded = await task.value
        cachedRecognizer = loaded
        recognizerLoadTask = nil
        return loaded
    }
}
