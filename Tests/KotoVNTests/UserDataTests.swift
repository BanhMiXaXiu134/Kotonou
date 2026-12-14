import Foundation
import SwiftData
import Testing
#if SWIFT_PACKAGE
@testable import KotoVNKit
#else
@testable import KotoVN
#endif

@Suite("SwiftData UserData Tests")
struct UserDataTests {
    @MainActor
    @Test("Create Notebook, save SavedItem, and query due flashcards")
    func notebookAndDueFlashcards() throws {
        let container = try UserDataStore.makeContainer(inMemory: true, enableCloudKit: false)
        let context = container.mainContext

        let notebook = Notebook(name: "JLPT N5", icon: "graduationcap.fill")
        context.insert(notebook)

        let now = Date()
        let pastDue = Calendar.current.date(byAdding: .hour, value: -2, to: now)!
        let futureDue = Calendar.current.date(byAdding: .day, value: 3, to: now)!

        let dueItem = SavedItem(
            entryType: .vocab,
            entryID: 1001,
            headword: "日本語",
            reading: "にほんご",
            meaningSummary: "tiếng Nhật",
            nextReviewDate: pastDue,
            notebook: notebook
        )
        let futureItem = SavedItem(
            entryType: .kanji,
            entryID: 4,
            headword: "学",
            reading: "ガク",
            hanViet: "HỌC",
            meaningSummary: "học tập",
            repetitions: 2,
            intervalDays: 6,
            nextReviewDate: futureDue,
            notebook: notebook
        )

        context.insert(dueItem)
        context.insert(futureItem)
        try context.save()

        let fetchedNotebooks = try context.fetch(FetchDescriptor<Notebook>())
        #expect(fetchedNotebooks.count == 1)
        #expect(fetchedNotebooks.first?.itemList.count == 2)

        let dueDescriptor = FetchDescriptor<SavedItem>(
            predicate: #Predicate<SavedItem> { item in
                item.nextReviewDate <= now
            }
        )
        let dueItems = try context.fetch(dueDescriptor)
        #expect(dueItems.count == 1)
        #expect(dueItems.first?.headword == "日本語")

        // Apply SM-2 review to due item and verify it is no longer due immediately
        let review = SRSAlgorithm.schedule(
            state: SRSState(
                repetitions: dueItem.repetitions,
                intervalDays: dueItem.intervalDays,
                easeFactor: dueItem.easeFactor
            ),
            rating: .good,
            now: now
        )
        dueItem.applySRSResult(review, reviewedAt: now)
        try context.save()

        let remainingDue = try context.fetch(dueDescriptor)
        #expect(remainingDue.isEmpty)
        #expect(dueItem.repetitions == 1)
        #expect(dueItem.intervalDays == 1)
    }

    @MainActor
    @Test("Default notebook creation helper is idempotent")
    func defaultNotebookCreation() throws {
        let container = try UserDataStore.makeContainer(inMemory: true)
        let context = container.mainContext

        UserDataStore.ensureDefaultNotebookIfNeeded(in: context)
        UserDataStore.ensureDefaultNotebookIfNeeded(in: context)

        let notebooks = try context.fetch(FetchDescriptor<Notebook>())
        #expect(notebooks.count == 1)
        #expect(notebooks.first?.name == "Yêu thích")
    }

    @MainActor
    @Test("UserEntryNote, CommunityMeaningCache, TranslationHistoryItem & .kotovn export/import deduplication")
    func notesCommunityCacheAndKotovnTransfer() throws {
        let container1 = try UserDataStore.makeContainer(inMemory: true)
        let ctx1 = container1.mainContext

        let note = UserEntryNote(
            entryKey: "vocab:1582710",
            headword: "日本",
            customMeanings: ["Xứ sở hoa anh đào"],
            personalNote: "Nhớ âm Hán-Việt: NHẬT BẢN",
            customExampleJP: "日本へ行きたい。",
            customExampleVI: "Tôi muốn đi Nhật."
        )
        let shared = CommunityMeaningCache(
            remoteID: UUID(),
            entryKey: "kanji:咲",
            headword: "咲",
            meaningVI: "nở rộ, mỉm cười",
            note: "Bộ Khẩu + Quan",
            authorName: "Lan Anh",
            upvotes: 12
        )
        let history = TranslationHistoryItem(
            sourceText: "今日はいい天気ですね。",
            translatedText: "Hôm nay thời tiết đẹp nhỉ.",
            directionRaw: "ja-vi"
        )
        ctx1.insert(note)
        ctx1.insert(shared)
        ctx1.insert(history)
        try ctx1.save()

        let exportedData = try MeaningTransferService.exportPackageData(context: ctx1)
        #expect(!exportedData.isEmpty)

        // Import into fresh container
        let container2 = try UserDataStore.makeContainer(inMemory: true)
        let ctx2 = container2.mainContext

        let firstSummary = try MeaningTransferService.importPackageData(exportedData, into: ctx2)
        #expect(firstSummary.notesAdded == 1)
        #expect(firstSummary.sharedAdded == 1)

        // Re-import exact same file -> 0 duplicates added
        let secondSummary = try MeaningTransferService.importPackageData(exportedData, into: ctx2)
        #expect(secondSummary.notesAdded == 0)
        #expect(secondSummary.sharedAdded == 0)

        let importedNotes = try ctx2.fetch(FetchDescriptor<UserEntryNote>())
        #expect(importedNotes.count == 1)
        #expect(importedNotes.first?.customMeanings == ["Xứ sở hoa anh đào"])
    }
}
