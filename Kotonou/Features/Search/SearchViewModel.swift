import Foundation
import Observation

@MainActor
@Observable
public final class SearchViewModel {
    public var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                activeJLPTBrowseLevel = nil
            }
            scheduleSearch()
        }
    }

    public var directionMode: SearchDirectionMode = .all {
        didSet {
            guard directionMode != oldValue else { return }
            if isQueryActive {
                executeImmediateSearch()
            }
        }
    }

    public var selectedTab: SearchFilterTab = .all {
        didSet {
            guard selectedTab != oldValue else { return }
            if hasResultsForCurrentTab {
                return
            }
            executeImmediateSearch()
        }
    }

    /// Optional JLPT filter (`1...5`) applied over active search results without re-querying SQLite.
    public var jlptFilter: Int? = nil

    public private(set) var activeJLPTBrowseLevel: Int?
    public private(set) var vocabResults: [VocabEntry] = []
    public private(set) var kanjiResults: [KanjiEntry] = []
    public private(set) var queryKanjiBreakdown: [KanjiEntry] = []
    public private(set) var grammarResults: [GrammarEntry] = []
    public private(set) var exampleResults: [ExampleSentence] = []
    public private(set) var spotlightVocab: [VocabEntry] = []
    public private(set) var hanVietByHeadword: [String: String] = [:]
    public private(set) var isSearching: Bool = false
    public private(set) var isLoadingMoreVocab: Bool = false
    public private(set) var errorMessage: String?

    private let database: DictionaryDatabase?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    private let debounceNanoseconds: UInt64
    private var currentVocabPageLimit: Int = 40
    public let pageSize: Int = 40

    public init(database: DictionaryDatabase?, debounceMilliseconds: UInt64 = 120) {
        self.database = database
        self.debounceNanoseconds = debounceMilliseconds * 1_000_000
    }

    /// Live Romaji-to-Kana pair shown as a tappable hint when typing ASCII Romaji.
    public var liveRomajiPreview: (romaji: String, kana: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              DictionaryDatabase.detectScript(trimmed) == .asciiAmbiguous else {
            return nil
        }
        return RomajiConverter.livePreviewPair(trimmed)
    }

    public var liveKanaPreview: String? {
        liveRomajiPreview?.kana
    }

    public var isQueryActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var displayedVocabResults: [VocabEntry] {
        guard let jlptFilter else { return vocabResults }
        return vocabResults.filter { $0.jlptLevel == jlptFilter }
    }

    public var displayedKanjiResults: [KanjiEntry] {
        guard let jlptFilter else { return kanjiResults }
        return kanjiResults.filter { $0.jlptLevel == jlptFilter }
    }

    public var displayedGrammarResults: [GrammarEntry] {
        guard let jlptFilter else { return grammarResults }
        return grammarResults.filter { $0.jlptLevel == jlptFilter }
    }

    public func resultCount(for tab: SearchFilterTab) -> Int {
        switch tab {
        case .all:
            return displayedVocabResults.count
                + displayedKanjiResults.count
                + displayedGrammarResults.count
                + exampleResults.count
        case .vocab:
            return displayedVocabResults.count
        case .kanji:
            return displayedKanjiResults.count
        case .examples:
            return exampleResults.count
        case .grammar:
            return displayedGrammarResults.count
        }
    }

    private var hasResultsForCurrentTab: Bool {
        resultCount(for: selectedTab) > 0
    }

    public var isCurrentTabEmpty: Bool {
        resultCount(for: selectedTab) == 0
    }

    public var totalResultCount: Int {
        vocabResults.count + kanjiResults.count + grammarResults.count + exampleResults.count
    }

    public func loadInitialIfNeeded() {
        if spotlightVocab.isEmpty {
            Task(priority: .utility) { [weak self] in
                await self?.loadSpotlightSuggestions()
            }
        }
    }

    public func loadSpotlightSuggestions(jlptLevel: Int = 5) async {
        guard let database else { return }
        if let pack = try? await database.fetchDailyStudyPack(jlptLevel: jlptLevel) {
            spotlightVocab = pack.vocabItems
        }
    }

    public func clearQuery() {
        searchTask?.cancel()
        searchGeneration &+= 1
        activeJLPTBrowseLevel = nil
        jlptFilter = nil
        isLoadingMoreVocab = false
        isSearching = false
        errorMessage = nil
        currentVocabPageLimit = pageSize
        vocabResults = []
        kanjiResults = []
        queryKanjiBreakdown = []
        grammarResults = []
        exampleResults = []
        hanVietByHeadword = [:]
        query = ""
    }

    public func applyLiveKanaConversion() {
        guard let kana = liveRomajiPreview?.kana else { return }
        query = kana
    }

    public func browseJLPTLevel(_ level: Int?) {
        activeJLPTBrowseLevel = level
        currentVocabPageLimit = pageSize
        if !query.isEmpty {
            query = ""
        }
        guard let level else {
            vocabResults = []
            kanjiResults = []
            queryKanjiBreakdown = []
            grammarResults = []
            exampleResults = []
            return
        }
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        searchTask = Task { [weak self] in
            guard let self else { return }
            await self.performJLPTBrowse(level: level, generation: generation)
        }
    }

    public var canLoadMoreVocab: Bool {
        (isQueryActive || activeJLPTBrowseLevel != nil)
            && currentVocabPageLimit < 100
            && vocabResults.count >= currentVocabPageLimit
            && !isLoadingMoreVocab
            && !isSearching
    }

    public func loadMoreVocab() {
        guard canLoadMoreVocab else { return }
        isLoadingMoreVocab = true
        currentVocabPageLimit = min(100, currentVocabPageLimit + pageSize)
        if let level = activeJLPTBrowseLevel {
            searchTask?.cancel()
            searchGeneration &+= 1
            let generation = searchGeneration
            searchTask = Task { [weak self] in
                await self?.performJLPTBrowse(level: level, generation: generation)
            }
        } else {
            executeImmediateSearch()
        }
    }

    public func loadMoreVocabIfNeeded(currentItem: VocabEntry) {
        guard vocabResults.last?.id == currentItem.id else { return }
        loadMoreVocab()
    }

    private func scheduleSearch() {
        currentVocabPageLimit = pageSize
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        let currentQuery = query

        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && activeJLPTBrowseLevel == nil {
            vocabResults = []
            kanjiResults = []
            queryKanjiBreakdown = []
            grammarResults = []
            exampleResults = []
            hanVietByHeadword = [:]
            isSearching = false
            return
        }

        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: self.debounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, generation == self.searchGeneration else { return }
            await self.performUnifiedSearch(query: currentQuery, generation: generation)
        }
    }

    private func executeImmediateSearch() {
        searchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        let currentQuery = query
        searchTask = Task { [weak self] in
            guard let self else { return }
            await self.performUnifiedSearch(query: currentQuery, generation: generation)
        }
    }

    /// Queries all dictionary scopes concurrently capped at `LIMIT 40` per page.
    public func performUnifiedSearch(query: String, generation: UInt64? = nil) async {
        let activeGeneration = generation ?? {
            searchGeneration &+= 1
            return searchGeneration
        }()

        guard let database else {
            errorMessage = "Cơ sở dữ liệu từ điển chưa được nạp."
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            vocabResults = []
            kanjiResults = []
            queryKanjiBreakdown = []
            grammarResults = []
            exampleResults = []
            isSearching = false
            return
        }

        isSearching = true
        errorMessage = nil
        defer {
            if activeGeneration == searchGeneration {
                isSearching = false
                isLoadingMoreVocab = false
            }
        }

        do {
            let vocabLimit = currentVocabPageLimit
            let hasKanjiChars = DictionaryDatabase.detectScript(trimmed) == .kanji
            async let vocabTask = database.searchVocab(query: trimmed, limit: vocabLimit)
            async let kanjiTask = database.searchKanji(query: trimmed, limit: pageSize)
            async let breakdownTask: [KanjiEntry] = hasKanjiChars ? (try await database.fetchKanji(inWord: trimmed)) : []
            async let grammarTask = database.searchGrammar(query: trimmed, limit: pageSize)
            async let examplesTask = database.searchExamples(query: trimmed, limit: pageSize)

            let (vocab, kanji, breakdown, grammar, examples) = try await (vocabTask, kanjiTask, breakdownTask, grammarTask, examplesTask)
            guard !Task.isCancelled, activeGeneration == searchGeneration else { return }

            var hvMap: [String: String] = [:]
            var missingHeadwords: [String] = []
            for entry in vocab {
                if !entry.hanViet.isEmpty {
                    hvMap[entry.headword] = entry.hanViet
                } else {
                    missingHeadwords.append(entry.headword)
                }
            }
            if !missingHeadwords.isEmpty,
               let fallback = try? await database.fetchHanVietByHeadword(for: missingHeadwords) {
                hvMap.merge(fallback) { current, _ in current }
            }
            guard !Task.isCancelled, activeGeneration == searchGeneration else { return }

            vocabResults = vocab
            kanjiResults = kanji
            queryKanjiBreakdown = breakdown
            grammarResults = grammar
            exampleResults = examples
            hanVietByHeadword = hvMap
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activeGeneration == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func performJLPTBrowse(level: Int, generation: UInt64) async {
        guard let database else { return }
        isSearching = true
        errorMessage = nil
        defer {
            if generation == searchGeneration {
                isSearching = false
                isLoadingMoreVocab = false
            }
        }
        do {
            let vocabLimit = currentVocabPageLimit
            async let vocabTask = database.fetchVocab(jlptLevel: level, limit: vocabLimit)
            async let kanjiTask = database.fetchKanji(jlptLevel: level, limit: pageSize)
            async let grammarTask = database.fetchGrammar(jlptLevel: level, limit: pageSize, offset: 0)
            let (vocab, kanji, grammar) = try await (vocabTask, kanjiTask, grammarTask)
            guard !Task.isCancelled, generation == searchGeneration else { return }

            var hvMap: [String: String] = [:]
            for entry in vocab where !entry.hanViet.isEmpty {
                hvMap[entry.headword] = entry.hanViet
            }
            vocabResults = vocab
            kanjiResults = kanji
            queryKanjiBreakdown = []
            grammarResults = grammar
            exampleResults = []
            hanVietByHeadword = hvMap
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == searchGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}
