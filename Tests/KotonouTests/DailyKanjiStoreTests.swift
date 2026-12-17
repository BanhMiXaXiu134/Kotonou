import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("DailyKanjiStore Tests")
@MainActor
struct DailyKanjiStoreTests {
    private func makePool() -> [KanjiEntry] {
        [
            KanjiEntry(id: 1, literal: "日", hanViet: "NHẬT", meaningVi: "mặt trời, ngày", strokeCount: 4, jlptLevel: 5, frequencyRank: 1, strokePathsJSON: "[]"),
            KanjiEntry(id: 2, literal: "月", hanViet: "NGUYỆT", meaningVi: "mặt trăng, tháng", strokeCount: 4, jlptLevel: 5, frequencyRank: 2, strokePathsJSON: "[]"),
            KanjiEntry(id: 3, literal: "火", hanViet: "HOẢ", meaningVi: "lửa", strokeCount: 4, jlptLevel: 5, frequencyRank: 3, strokePathsJSON: "[]"),
            KanjiEntry(id: 4, literal: "水", hanViet: "THUỶ", meaningVi: "nước", strokeCount: 4, jlptLevel: 5, frequencyRank: 4, strokePathsJSON: "[]"),
            KanjiEntry(id: 5, literal: "木", hanViet: "MỘC", meaningVi: "cây cối", strokeCount: 4, jlptLevel: 5, frequencyRank: 5, strokePathsJSON: "[]"),
            KanjiEntry(id: 6, literal: "金", hanViet: "KIM", meaningVi: "vàng, kim loại, tiền", strokeCount: 8, jlptLevel: 5, frequencyRank: 6, strokePathsJSON: "[]")
        ]
    }

    @Test("stableDayHash is deterministic and distinct across calendar days")
    func deterministicDayHash() {
        let h1 = DailyKanjiStore.stableDayHash("2026-12-17", salt: 39_595)
        let h2 = DailyKanjiStore.stableDayHash("2026-12-17", salt: 39_595)
        let hNext = DailyKanjiStore.stableDayHash("2026-12-18", salt: 39_595)
        #expect(h1 == h2)
        #expect(h1 != hNext)
    }

    @Test("Same-day answer persists, updates streak cleanly on midnight rollover, and isolates bonus round")
    func dailyPersistenceRolloverAndBonusIsolation() async {
        let suiteName = "kotonou.daily_kanji.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 8))!

        let pool = makePool()
        let store = DailyKanjiStore(userDefaults: defaults, storageKey: "test_daily", now: day1, calendar: cal)
        await store.hydrateFromPool(pool, targetLevel: 5)

        let pickedDay1 = store.dailyKanji
        #expect(pickedDay1 != nil)
        #expect(store.dailyOptions.count == 4)
        #expect(store.isDailyCompleted == false)

        // Submitting the daily answer marks today complete and sets streak = 1
        let correctID = store.dailyCorrectOptionID
        store.submitAnswer(optionID: correctID, now: day1, calendar: cal)
        #expect(store.isDailyCompleted == true)
        #expect(store.streakCount == 1)

        // Reloading from UserDefaults on the same day restores completion & same Kanji
        let reloaded = DailyKanjiStore(userDefaults: defaults, storageKey: "test_daily", now: day1, calendar: cal)
        await reloaded.hydrateFromPool(pool, targetLevel: 5)
        #expect(reloaded.isDailyCompleted == true)
        #expect(reloaded.dailyKanji?.id == pickedDay1?.id)
        #expect(reloaded.streakCount == 1)

        // Bonus round stays isolated from daily state
        await reloaded.startBonusRound(database: nil, targetLevel: 5)
        #expect(reloaded.isBonusMode == true)
        #expect(reloaded.activeIsAnswered == false)
        reloaded.submitAnswer(optionID: reloaded.bonusCorrectOptionID, now: day1, calendar: cal)
        #expect(reloaded.bonusIsAnswered == true)
        reloaded.returnToToday()
        #expect(reloaded.isBonusMode == false)
        #expect(reloaded.isDailyCompleted == true)
        #expect(reloaded.streakCount == 1)

        // Midnight rollover onto consecutive day resets today's answer while preserving streak = 1 -> increments to 2 on submit
        let didRoll = reloaded.applyRolloverIfNeeded(now: day2, calendar: cal)
        #expect(didRoll == true)
        #expect(reloaded.isDailyCompleted == false)
        #expect(reloaded.streakCount == 1)
        await reloaded.hydrateFromPool(pool, targetLevel: 5)
        reloaded.submitAnswer(optionID: reloaded.dailyCorrectOptionID, now: day2, calendar: cal)
        #expect(reloaded.streakCount == 2)
    }
}
