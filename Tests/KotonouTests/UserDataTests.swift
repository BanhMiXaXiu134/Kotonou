import Foundation
import SwiftData
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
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
    @Test("UserEntryNote, CommunityMeaningCache, TranslationHistoryItem & .kotonou export/import deduplication")
    func notesCommunityCacheAndKotonouTransfer() throws {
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

    @MainActor
    @Test("Deleting an individual TranslationHistoryItem removes only the targeted entry")
    func individualTranslationHistoryDeletion() throws {
        let container = try UserDataStore.makeContainer(inMemory: true)
        let context = container.mainContext

        let first = TranslationHistoryItem(
            sourceText: "おはようございます。",
            translatedText: "Chào buổi sáng.",
            directionRaw: "ja-vi"
        )
        let second = TranslationHistoryItem(
            sourceText: "駅はどこですか。",
            translatedText: "Nhà ga ở đâu vậy?",
            directionRaw: "ja-vi"
        )
        let third = TranslationHistoryItem(
            sourceText: "Cảm ơn bạn rất nhiều.",
            translatedText: "どうもありがとうございます。",
            directionRaw: "vi-ja"
        )

        context.insert(first)
        context.insert(second)
        context.insert(third)
        try context.save()

        context.delete(second)
        try context.save()

        let remaining = try context.fetch(FetchDescriptor<TranslationHistoryItem>())
        #expect(remaining.count == 2)
        #expect(remaining.contains(where: { $0.sourceText == "おはようございます。" }))
        #expect(remaining.contains(where: { $0.sourceText == "Cảm ơn bạn rất nhiều." }))
        #expect(!remaining.contains(where: { $0.sourceText == "駅はどこですか。" }))
    }

    @Test("Legacy KotoVN store, caches, and UserDefaults migrate cleanly to Kotonou without overwriting existing data")
    func legacyKotoVNDataMigration() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("kotonou_migration_test_\(UUID().uuidString)", isDirectory: true)
        let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let caches = tempRoot.appendingPathComponent("Caches", isDirectory: true)
        try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // Legacy SwiftData store + sidecars
        try Data("store-bytes".utf8).write(to: appSupport.appendingPathComponent("KotoVN.store"))
        try Data("wal-bytes".utf8).write(to: appSupport.appendingPathComponent("KotoVN.store-wal"))
        try Data("shm-bytes".utf8).write(to: appSupport.appendingPathComponent("KotoVN.store-shm"))

        // Legacy History & Cache directories
        let legacyHistory = appSupport.appendingPathComponent("KotoVN_History", isDirectory: true)
        try fm.createDirectory(at: legacyHistory, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: legacyHistory.appendingPathComponent("search_history_v2.json"))

        let legacyTTS = caches.appendingPathComponent("KotoVN_TTS", isDirectory: true)
        try fm.createDirectory(at: legacyTTS, withIntermediateDirectories: true)
        try Data("mp3".utf8).write(to: legacyTTS.appendingPathComponent("sample.mp3"))

        let legacyHW = caches.appendingPathComponent("KotoVN_Handwriting", isDirectory: true)
        try fm.createDirectory(at: legacyHW, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: legacyHW.appendingPathComponent("templates_v14.bin"))

        let suiteName = "kotonou.test.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("TestLearner", forKey: "kotovn_author_name")
        defaults.set(["2026-12-14"], forKey: "kotovn_study_stamp_days")
        defaults.set("ăn uống", forKey: "kotovn.vi_translation.101")
        // Pre-existing new key should NOT be overwritten
        defaults.set("ExistingName", forKey: "kotonou_anonymous_device_id")
        defaults.set("OldDeviceID", forKey: "kotovn_anonymous_device_id")

        UserDataStore.migrateLegacyDataIfNeeded(
            fileManager: fm,
            defaults: defaults,
            applicationSupportDirectory: appSupport,
            cachesDirectory: caches
        )

        #expect(fm.fileExists(atPath: appSupport.appendingPathComponent("Kotonou.store").path))
        #expect(fm.fileExists(atPath: appSupport.appendingPathComponent("Kotonou.store-wal").path))
        #expect(fm.fileExists(atPath: appSupport.appendingPathComponent("Kotonou.store-shm").path))
        #expect(fm.fileExists(atPath: appSupport.appendingPathComponent("Kotonou_History/search_history_v2.json").path))
        #expect(fm.fileExists(atPath: caches.appendingPathComponent("Kotonou_TTS/sample.mp3").path))
        #expect(fm.fileExists(atPath: caches.appendingPathComponent("Kotonou_Handwriting/templates_v14.bin").path))

        #expect(defaults.string(forKey: "kotonou_author_name") == "TestLearner")
        #expect(defaults.stringArray(forKey: "kotonou_study_stamp_days") == ["2026-12-14"])
        #expect(defaults.string(forKey: "kotonou.vi_translation.101") == "ăn uống")
        #expect(defaults.string(forKey: "kotonou_anonymous_device_id") == "ExistingName")
    }
}
