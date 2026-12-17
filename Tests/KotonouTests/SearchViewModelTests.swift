import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("SearchViewModel Tests")
@MainActor
struct SearchViewModelTests {
    private func openDB() throws -> DictionaryDatabase {
        try DictionaryDatabase.openBundled()
    }

    private func waitUntilSearchFinishes(_ vm: SearchViewModel, timeoutSeconds: TimeInterval = 3.0) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while (vm.isSearching || vm.isLoadingMoreVocab) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("Rapid query typing debounces and cancels stale intermediate searches")
    func rapidTypingCancelsStaleSearch() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 60)

        vm.query = "mizu"
        try await Task.sleep(for: .milliseconds(15))
        vm.query = "sakura"
        try await Task.sleep(for: .milliseconds(15))
        vm.query = "日本"

        // Wait past debounce window so final search starts, then await completion
        try await Task.sleep(for: .milliseconds(90))
        await waitUntilSearchFinishes(vm)

        #expect(vm.isSearching == false)
        #expect(!vm.vocabResults.isEmpty)
        #expect(vm.vocabResults.contains(where: { $0.headword.contains("日本") }))
        #expect(!vm.queryKanjiBreakdown.isEmpty)
    }

    @Test("jlptFilter filters displayed results without mutating underlying search arrays")
    func jlptFilteringPreservesUnderlyingResults() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 0)

        await vm.performUnifiedSearch(query: "日")
        let totalVocab = vm.vocabResults.count
        #expect(totalVocab > 0)

        vm.jlptFilter = 5
        let filteredN5 = vm.displayedVocabResults
        #expect(filteredN5.allSatisfy { $0.jlptLevel == 5 })
        #expect(vm.vocabResults.count == totalVocab)

        vm.jlptFilter = nil
        #expect(vm.displayedVocabResults.count == totalVocab)
    }

    @Test("directionMode switch triggers fresh immediate search for active query")
    func directionModeSwitchesCleanly() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 0)

        vm.query = "ăn"
        try await Task.sleep(for: .milliseconds(30))
        await waitUntilSearchFinishes(vm)
        #expect(!vm.vocabResults.isEmpty)

        vm.directionMode = .viToJa
        try await Task.sleep(for: .milliseconds(30))
        await waitUntilSearchFinishes(vm)

        #expect(vm.directionMode == .viToJa)
        #expect(vm.errorMessage == nil)
        #expect(!vm.vocabResults.isEmpty)
    }

    @Test("loadMoreVocab increases results beyond initial page and guards duplicate calls")
    func loadMoreVocabPaginationAndGuard() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 0)

        vm.query = "あ"
        try await Task.sleep(for: .milliseconds(30))
        await waitUntilSearchFinishes(vm)

        let initialCount = vm.vocabResults.count
        #expect(initialCount == vm.pageSize)
        #expect(vm.canLoadMoreVocab == true)

        vm.loadMoreVocab()
        #expect(vm.isLoadingMoreVocab == true)
        #expect(vm.canLoadMoreVocab == false)

        // Duplicate call while already loading should be ignored by guard
        vm.loadMoreVocab()

        await waitUntilSearchFinishes(vm)

        #expect(vm.isLoadingMoreVocab == false)
        #expect(vm.vocabResults.count > initialCount)
        #expect(vm.vocabResults.count <= 80)
    }

    @Test("clearQuery resets query, results, filters, and browse state")
    func clearQueryResetsEverything() async throws {
        let db = try openDB()
        let vm = SearchViewModel(database: db, debounceMilliseconds: 0)

        vm.query = "食べる"
        try await Task.sleep(for: .milliseconds(30))
        await waitUntilSearchFinishes(vm)
        vm.jlptFilter = 5
        #expect(!vm.vocabResults.isEmpty)

        vm.clearQuery()

        #expect(vm.query.isEmpty)
        #expect(vm.jlptFilter == nil)
        #expect(vm.activeJLPTBrowseLevel == nil)
        #expect(vm.isLoadingMoreVocab == false)
        #expect(vm.vocabResults.isEmpty)
        #expect(vm.kanjiResults.isEmpty)
        #expect(vm.grammarResults.isEmpty)
        #expect(vm.exampleResults.isEmpty)
        #expect(vm.queryKanjiBreakdown.isEmpty)
    }
}
