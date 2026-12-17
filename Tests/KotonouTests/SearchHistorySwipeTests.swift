import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("SearchHistorySwipe & Executor Tests")
@MainActor
struct SearchHistorySwipeTests {
    private func makeStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kotonou_swipe_test_\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    @Test("HistoryActionExecutor suppresses row tap during swipe actions and routes query vs entry taps")
    func executorGuardsSwipeActions() {
        let queryEntry = SearchHistoryEntry(
            id: "q:taberu",
            kind: .query,
            entryId: nil,
            title: "taberu",
            reading: nil,
            hanViet: nil,
            meaning: nil,
            jlptLevel: nil
        )
        let vocabEntry = SearchHistoryEntry(
            id: "v:10",
            kind: .vocab,
            entryId: 10,
            title: "食べる",
            reading: "たべる",
            hanViet: "THỰC",
            meaning: "ăn",
            jlptLevel: 5
        )

        var searchedQuery: String?
        var openedEntry: SearchHistoryEntry?

        let blocked = HistoryActionExecutor.open(
            entry: queryEntry,
            isPerformingSwipeAction: true,
            onSearchQuery: { searchedQuery = $0 },
            onOpenEntry: { openedEntry = $0 }
        )
        #expect(blocked == false)
        #expect(searchedQuery == nil)

        let ranQuery = HistoryActionExecutor.open(
            entry: queryEntry,
            isPerformingSwipeAction: false,
            onSearchQuery: { searchedQuery = $0 },
            onOpenEntry: { openedEntry = $0 }
        )
        #expect(ranQuery == true)
        #expect(searchedQuery == "taberu")
        #expect(openedEntry == nil)

        let ranEntry = HistoryActionExecutor.open(
            entry: vocabEntry,
            isPerformingSwipeAction: false,
            onSearchQuery: { searchedQuery = $0 },
            onOpenEntry: { openedEntry = $0 }
        )
        #expect(ranEntry == true)
        #expect(openedEntry?.id == "v:10")
    }

    @Test("Pin, unpin, and delete mutations remain consistent across native swipe lifecycle")
    func pinUnpinAndDeleteConsistency() {
        let url = makeStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = SearchHistoryStore(storageURL: url)

        store.recordSubmittedQuery("日本", resultCount: 4)
        store.recordSubmittedQuery("桜", resultCount: 2)
        guard let firstID = store.entries.last?.id else {
            Issue.record("Expected entries in store")
            return
        }

        store.togglePin(id: firstID)
        #expect(store.entries.first?.id == firstID)
        #expect(store.entries.first?.isPinned == true)

        store.clearUnpinned()
        #expect(store.entries.count == 1)
        #expect(store.entries.first?.id == firstID)

        store.togglePin(id: firstID)
        #expect(store.entries.first?.isPinned == false)

        store.delete(id: firstID)
        #expect(store.entries.isEmpty)
    }
}
