import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

private actor MockNotificationCenter: UserNotificationCenterScheduling {
    var authStatus: StudyNotificationAuthorization = .authorized
    var pending: [String] = []
    var added: [ScheduledNotificationDescriptor] = []
    var removed: [String] = []

    func authorizationStatus() async -> StudyNotificationAuthorization { authStatus }
    func requestAuthorization() async -> Bool { authStatus == .authorized }

    func pendingIdentifiers() async -> [String] {
        pending + added.map(\.identifier)
    }

    func removePending(identifiers: [String]) async {
        removed.append(contentsOf: identifiers)
        let idSet = Set(identifiers)
        pending.removeAll { idSet.contains($0) }
        added.removeAll { idSet.contains($0.identifier) }
    }

    func add(_ descriptor: ScheduledNotificationDescriptor) async throws {
        added.append(descriptor)
    }

    func seedExternal(identifier: String) {
        pending.append(identifier)
    }
}

@Suite("StudyNotificationManager Tests")
struct StudyNotificationManagerTests {
    @Test("Frequency hard-clamps to 1...3 and maps to respectful daytime slots")
    func frequencyClampingAndSlots() {
        #expect(StudyNotificationManager.clampedFrequency(-2) == 1)
        #expect(StudyNotificationManager.clampedFrequency(0) == 1)
        #expect(StudyNotificationManager.clampedFrequency(1) == 1)
        #expect(StudyNotificationManager.clampedFrequency(2) == 2)
        #expect(StudyNotificationManager.clampedFrequency(3) == 3)
        #expect(StudyNotificationManager.clampedFrequency(5) == 3)

        #expect(StudyNotificationManager.slots(forPerDay: 1).map(\.displayString) == ["20:00"])
        #expect(StudyNotificationManager.slots(forPerDay: 2).map(\.displayString) == ["08:30", "20:00"])
        #expect(StudyNotificationManager.slots(forPerDay: 3).map(\.displayString) == ["08:30", "13:00", "20:00"])
    }

    @Test("60-ID rolling deduplication avoids repeats and caps history length")
    func rollingDeduplication() {
        let pool = (1...80).map { i in
            StudyNotificationItem(
                dedupeKey: "vocab:\(i)",
                title: "Từ hay · \(i)",
                body: "Nghĩa \(i)",
                deepLink: .vocab(Int64(i))
            )
        }
        let recent = (1...60).map { "vocab:\($0)" }
        let (selected, updated) = StudyNotificationManager.selectNonRepeatingItems(
            from: pool,
            needed: 10,
            recentHistory: recent
        )
        #expect(selected.count == 10)
        #expect(selected.first?.dedupeKey == "vocab:61")
        #expect(Set(selected.map(\.dedupeKey)).isDisjoint(with: Set(recent)))
        #expect(updated.count == StudyNotificationManager.maxHistoryCount)
    }

    @Test("Toggle off removes only kotonou.study.* requests and keeps external notifications intact")
    func toggleOffCancelsOnlyStudyPrefix() async {
        let suiteName = "kotonou.notif.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockNotificationCenter()
        await mock.seedExternal(identifier: "external.other.app.reminder")
        let manager = StudyNotificationManager(center: mock, defaultsSuiteName: suiteName)

        let pool = (1...30).map { i in
            StudyNotificationItem(
                dedupeKey: "vocab:\(i)",
                title: "Từ hay · \(i)",
                body: "Nghĩa \(i)",
                deepLink: .vocab(Int64(i))
            )
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 0))!

        await manager.rescheduleWithPool(pool: pool, enabled: true, perDay: 5, now: now, calendar: cal)
        let scheduledCount = await mock.added.count
        #expect(scheduledCount == 21) // clamped to 3/day * 7 days = 21

        await manager.rescheduleWithPool(pool: pool, enabled: false, perDay: 2, now: now, calendar: cal)
        let afterOff = await mock.pendingIdentifiers()
        #expect(afterOff == ["external.other.app.reminder"])
    }

    @Test("Deep-link userInfo round-trips cleanly for vocab and grammar")
    func deepLinkParsing() {
        let vocabLink = StudyNotificationDeepLink.vocab(1337190)
        #expect(StudyNotificationDeepLink.parse(userInfo: vocabLink.userInfo) == vocabLink)

        let grammarLink = StudyNotificationDeepLink.grammar(42)
        #expect(StudyNotificationDeepLink.parse(userInfo: grammarLink.userInfo) == grammarLink)

        #expect(StudyNotificationDeepLink.parse(userInfo: ["entryType": "vocab", "entryID": 99]) == .vocab(99))
        #expect(StudyNotificationDeepLink.parse(userInfo: ["entryType": "unknown", "entryID": "1"]) == nil)
        #expect(StudyNotificationDeepLink.parse(userInfo: ["entryType": "vocab"]) == nil)
    }
}
