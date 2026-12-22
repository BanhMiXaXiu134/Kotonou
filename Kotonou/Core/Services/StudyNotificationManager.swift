import Foundation
@preconcurrency import UserNotifications

public enum StudyNotificationContentMix: String, CaseIterable, Identifiable, Codable, Sendable {
    case mixed
    case vocabOnly
    case grammarOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mixed: return "Từ vựng & Ngữ pháp"
        case .vocabOnly: return "Chỉ từ vựng"
        case .grammarOnly: return "Chỉ ngữ pháp"
        }
    }
}

public enum StudyNotificationDeepLink: Equatable, Sendable {
    case vocab(Int64)
    case grammar(Int64)

    public var userInfo: [String: String] {
        switch self {
        case .vocab(let id):
            return ["entryType": "vocab", "entryID": String(id)]
        case .grammar(let id):
            return ["entryType": "grammar", "entryID": String(id)]
        }
    }

    public static func parse(userInfo: [AnyHashable: Any]) -> StudyNotificationDeepLink? {
        guard let type = userInfo["entryType"] as? String else { return nil }
        let rawID: Int64?
        if let idStr = userInfo["entryID"] as? String {
            let trimmed = idStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }) else {
                return nil
            }
            rawID = Int64(trimmed)
        } else if let idNum = userInfo["entryID"] as? NSNumber {
            guard CFGetTypeID(idNum) != CFBooleanGetTypeID(),
                  idNum.doubleValue.isFinite,
                  Double(idNum.int64Value) == idNum.doubleValue else {
                return nil
            }
            rawID = idNum.int64Value
        } else {
            rawID = nil
        }
        guard let entryID = rawID, entryID > 0 else { return nil }

        switch type {
        case "vocab": return .vocab(entryID)
        case "grammar": return .grammar(entryID)
        default: return nil
        }
    }
}

public struct StudyNotificationSlot: Equatable, Sendable {
    public let hour: Int
    public let minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    public var displayString: String {
        String(format: "%02d:%02d", hour, minute)
    }
}

public struct StudyNotificationItem: Equatable, Sendable {
    public let dedupeKey: String
    public let title: String
    public let body: String
    public let deepLink: StudyNotificationDeepLink

    public init(dedupeKey: String, title: String, body: String, deepLink: StudyNotificationDeepLink) {
        self.dedupeKey = dedupeKey
        self.title = title
        self.body = body
        self.deepLink = deepLink
    }
}

public struct ScheduledNotificationDescriptor: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let userInfo: [String: String]
    public let fireDateComponents: DateComponents?
    public let intervalSeconds: TimeInterval?

    public init(
        identifier: String,
        title: String,
        body: String,
        userInfo: [String: String],
        fireDateComponents: DateComponents? = nil,
        intervalSeconds: TimeInterval? = nil
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.userInfo = userInfo
        self.fireDateComponents = fireDateComponents
        self.intervalSeconds = intervalSeconds
    }
}

public enum StudyNotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

public protocol UserNotificationCenterScheduling: Sendable {
    func authorizationStatus() async -> StudyNotificationAuthorization
    func requestAuthorization() async -> Bool
    func pendingIdentifiers() async -> [String]
    func removePending(identifiers: [String]) async
    func add(_ descriptor: ScheduledNotificationDescriptor) async throws
}

public final class SystemUserNotificationCenter: UserNotificationCenterScheduling, @unchecked Sendable {
    public init() {}

    public func authorizationStatus() async -> StudyNotificationAuthorization {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .denied
        }
    }

    public func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func pendingIdentifiers() async -> [String] {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return requests.map(\.identifier)
    }

    public func removePending(identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func add(_ descriptor: ScheduledNotificationDescriptor) async throws {
        let content = UNMutableNotificationContent()
        content.title = descriptor.title
        content.body = descriptor.body
        content.sound = .default
        content.userInfo = descriptor.userInfo

        let trigger: UNNotificationTrigger
        if let components = descriptor.fireDateComponents {
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        } else {
            let seconds = max(1, descriptor.intervalSeconds ?? 5)
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        }

        let request = UNNotificationRequest(identifier: descriptor.identifier, content: content, trigger: trigger)
        try await UNUserNotificationCenter.current().add(request)
    }
}

/// Manages calm, opt-in daily Japanese discovery notifications (strictly clamped to 1–3/day,
/// daytime-only slots, 7-day rolling schedule, 60-ID deduplication, deep-link routing).
public actor StudyNotificationManager {
    public nonisolated static let identifierPrefix = "kotonou.study."
    public nonisolated static let previewIdentifier = "kotonou.study.preview"
    public nonisolated static let maxDaysAhead = 7
    public nonisolated static let maxHistoryCount = 60
    public nonisolated static let minPerDay = 1
    public nonisolated static let maxPerDay = 3

    private let center: any UserNotificationCenterScheduling
    private let defaultsSuiteName: String?

    public init(
        center: any UserNotificationCenterScheduling = SystemUserNotificationCenter(),
        defaultsSuiteName: String? = nil
    ) {
        self.center = center
        self.defaultsSuiteName = defaultsSuiteName
    }

    private var defaults: UserDefaults {
        defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    // MARK: - Pure Static Helpers (Unit-Testable)

    public nonisolated static func clampedFrequency(_ value: Int) -> Int {
        if value <= 0 { return minPerDay }
        return min(max(value, minPerDay), maxPerDay)
    }

    public nonisolated static func slots(forPerDay rawCount: Int) -> [StudyNotificationSlot] {
        switch clampedFrequency(rawCount) {
        case 1:
            return [StudyNotificationSlot(hour: 20, minute: 0)]
        case 2:
            return [
                StudyNotificationSlot(hour: 8, minute: 30),
                StudyNotificationSlot(hour: 20, minute: 0)
            ]
        default:
            return [
                StudyNotificationSlot(hour: 8, minute: 30),
                StudyNotificationSlot(hour: 13, minute: 0),
                StudyNotificationSlot(hour: 20, minute: 0)
            ]
        }
    }

    public nonisolated static func slotSummary(forPerDay rawCount: Int) -> String {
        slots(forPerDay: rawCount).map(\.displayString).joined(separator: " · ")
    }

    public nonisolated static func selectNonRepeatingItems(
        from pool: [StudyNotificationItem],
        needed: Int,
        recentHistory: [String]
    ) -> (selected: [StudyNotificationItem], updatedHistory: [String]) {
        guard needed > 0, !pool.isEmpty else {
            return ([], Array(recentHistory.suffix(maxHistoryCount)))
        }
        let blocked = Set(recentHistory.suffix(maxHistoryCount))
        var chosen: [StudyNotificationItem] = []
        var usedKeys = Set<String>()

        for item in pool where !blocked.contains(item.dedupeKey) && usedKeys.insert(item.dedupeKey).inserted {
            chosen.append(item)
            if chosen.count >= needed { break }
        }

        if chosen.count < needed {
            for item in pool where usedKeys.insert(item.dedupeKey).inserted {
                chosen.append(item)
                if chosen.count >= needed { break }
            }
        }

        let updatedHistory = Array((recentHistory + chosen.map(\.dedupeKey)).suffix(maxHistoryCount))
        return (chosen, updatedHistory)
    }

    public nonisolated static func formatVocabItem(_ vocab: VocabEntry, example: ExampleSentence?) -> StudyNotificationItem {
        let readingPart = (!vocab.reading.isEmpty && vocab.reading != vocab.headword) ? " (\(vocab.reading))" : ""
        let title = "Từ hay · \(vocab.headword)\(readingPart)"
        let gloss = vocab.cleanPrimaryGlossVi
        let body: String
        if let jp = example?.jpText.trimmingCharacters(in: .whitespacesAndNewlines), !jp.isEmpty {
            body = "\(gloss) — \(truncate(jp, maxLength: 64))"
        } else {
            body = gloss
        }
        return StudyNotificationItem(
            dedupeKey: "vocab:\(vocab.id)",
            title: title,
            body: body,
            deepLink: .vocab(vocab.id)
        )
    }

    public nonisolated static func formatGrammarItem(_ grammar: GrammarEntry, example: ExampleSentence?) -> StudyNotificationItem {
        let title = "Ngữ pháp · \(grammar.pattern)"
        let meaning = VocabEntry.stripEnglishMarker(grammar.shortMeaningVi)
        let body: String
        if let jp = example?.jpText.trimmingCharacters(in: .whitespacesAndNewlines), !jp.isEmpty {
            body = "\(meaning) — \(truncate(jp, maxLength: 64))"
        } else {
            body = meaning
        }
        return StudyNotificationItem(
            dedupeKey: "grammar:\(grammar.id)",
            title: title,
            body: body,
            deepLink: .grammar(grammar.id)
        )
    }

    private nonisolated static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
    }

    // MARK: - Authorization & Scheduling

    public func authorizationStatus() async -> StudyNotificationAuthorization {
        await center.authorizationStatus()
    }

    public func requestAuthorization() async -> Bool {
        await center.requestAuthorization()
    }

    public func cancelAllStudyNotifications() async {
        let pending = await center.pendingIdentifiers()
        let ours = pending.filter { $0.hasPrefix(Self.identifierPrefix) }
        await center.removePending(identifiers: ours)
    }

    public func refreshScheduleIfEnabled(
        database: DictionaryDatabase?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        let enabled = defaults.bool(forKey: KotoSettingsKeys.notificationsEnabled)
        guard enabled else {
            await cancelAllStudyNotifications()
            return
        }
        let status = await center.authorizationStatus()
        guard status == .authorized else {
            await cancelAllStudyNotifications()
            return
        }
        guard let database else { return }

        let storedFreq = defaults.object(forKey: KotoSettingsKeys.notificationsPerDay) as? Int ?? 2
        let freq = Self.clampedFrequency(storedFreq)
        let mix = StudyNotificationContentMix(
            rawValue: defaults.string(forKey: KotoSettingsKeys.notificationContentMix) ?? ""
        ) ?? .mixed

        await reschedule(
            database: database,
            enabled: true,
            perDay: freq,
            mix: mix,
            now: now,
            calendar: calendar
        )
    }

    public func reschedule(
        database: DictionaryDatabase?,
        enabled: Bool,
        perDay: Int,
        mix: StudyNotificationContentMix,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        await cancelAllStudyNotifications()
        guard enabled else { return }

        let clampedFreq = Self.clampedFrequency(perDay)
        let daySlots = Self.slots(forPerDay: clampedFreq)

        // Compute upcoming calendar slots across the next 7 days (<= 21 notifications).
        var targetComponents: [(identifier: String, components: DateComponents)] = []
        let startOfToday = calendar.startOfDay(for: now)
        for dayOffset in 0..<Self.maxDaysAhead {
            guard let dayDate = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else { continue }
            for (slotIndex, slot) in daySlots.enumerated() {
                var comps = calendar.dateComponents([.year, .month, .day], from: dayDate)
                comps.hour = slot.hour
                comps.minute = slot.minute
                comps.second = 0
                guard let fireDate = calendar.date(from: comps), fireDate > now else { continue }
                let id = "\(Self.identifierPrefix)\(dayOffset).\(slotIndex)"
                targetComponents.append((id, comps))
            }
        }
        guard !targetComponents.isEmpty else { return }

        let pool = await buildItemPool(database: database, mix: mix)
        guard !pool.isEmpty else { return }

        let history = defaults.stringArray(forKey: KotoSettingsKeys.notificationHistoryIDs) ?? []
        let (chosen, updatedHistory) = Self.selectNonRepeatingItems(
            from: pool,
            needed: targetComponents.count,
            recentHistory: history
        )
        defaults.set(updatedHistory, forKey: KotoSettingsKeys.notificationHistoryIDs)

        for (idx, item) in chosen.enumerated() {
            let slot = targetComponents[idx]
            let descriptor = ScheduledNotificationDescriptor(
                identifier: slot.identifier,
                title: item.title,
                body: item.body,
                userInfo: item.deepLink.userInfo,
                fireDateComponents: slot.components
            )
            try? await center.add(descriptor)
        }
    }

    /// Testable overload scheduling from an already-fetched pool of items (no SQLite required).
    public func rescheduleWithPool(
        pool: [StudyNotificationItem],
        enabled: Bool,
        perDay: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        await cancelAllStudyNotifications()
        guard enabled else { return }

        let clampedFreq = Self.clampedFrequency(perDay)
        let daySlots = Self.slots(forPerDay: clampedFreq)
        let startOfToday = calendar.startOfDay(for: now)

        var targetComponents: [(identifier: String, components: DateComponents)] = []
        for dayOffset in 0..<Self.maxDaysAhead {
            guard let dayDate = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else { continue }
            for (slotIndex, slot) in daySlots.enumerated() {
                var comps = calendar.dateComponents([.year, .month, .day], from: dayDate)
                comps.hour = slot.hour
                comps.minute = slot.minute
                comps.second = 0
                guard let fireDate = calendar.date(from: comps), fireDate > now else { continue }
                targetComponents.append(("\(Self.identifierPrefix)\(dayOffset).\(slotIndex)", comps))
            }
        }
        guard !targetComponents.isEmpty else { return }

        let history = defaults.stringArray(forKey: KotoSettingsKeys.notificationHistoryIDs) ?? []
        let (chosen, updatedHistory) = Self.selectNonRepeatingItems(
            from: pool,
            needed: targetComponents.count,
            recentHistory: history
        )
        defaults.set(updatedHistory, forKey: KotoSettingsKeys.notificationHistoryIDs)

        for (idx, item) in chosen.enumerated() {
            let slot = targetComponents[idx]
            try? await center.add(
                ScheduledNotificationDescriptor(
                    identifier: slot.identifier,
                    title: item.title,
                    body: item.body,
                    userInfo: item.deepLink.userInfo,
                    fireDateComponents: slot.components
                )
            )
        }
    }

    /// Schedules a single 5-second preview notification to test delivery and deep-link routing live.
    public func schedulePreviewNotification(
        database: DictionaryDatabase?,
        mix: StudyNotificationContentMix
    ) async -> Bool {
        var status = await center.authorizationStatus()
        if status == .notDetermined {
            let granted = await center.requestAuthorization()
            status = granted ? .authorized : .denied
        }
        guard status == .authorized else { return false }

        let pool = await buildItemPool(database: database, mix: mix)
        guard let sample = pool.first else { return false }

        let descriptor = ScheduledNotificationDescriptor(
            identifier: Self.previewIdentifier,
            title: sample.title,
            body: sample.body,
            userInfo: sample.deepLink.userInfo,
            intervalSeconds: 5
        )
        do {
            try await center.add(descriptor)
            return true
        } catch {
            return false
        }
    }

    private func buildItemPool(
        database: DictionaryDatabase?,
        mix: StudyNotificationContentMix
    ) async -> [StudyNotificationItem] {
        guard let database else { return [] }
        switch mix {
        case .vocabOnly:
            let rows = (try? await database.fetchNotificationVocabPool(limit: 80)) ?? []
            return rows.map { Self.formatVocabItem($0.vocab, example: $0.example) }
        case .grammarOnly:
            let rows = (try? await database.fetchNotificationGrammarPool(limit: 60)) ?? []
            return rows.map { Self.formatGrammarItem($0.grammar, example: $0.example) }
        case .mixed:
            async let vocabRows = (try? database.fetchNotificationVocabPool(limit: 50)) ?? []
            async let grammarRows = (try? database.fetchNotificationGrammarPool(limit: 30)) ?? []
            let vocabItems = await vocabRows.map { Self.formatVocabItem($0.vocab, example: $0.example) }
            let grammarItems = await grammarRows.map { Self.formatGrammarItem($0.grammar, example: $0.example) }

            // Interleave vocab and grammar smoothly
            var combined: [StudyNotificationItem] = []
            let maxCount = max(vocabItems.count, grammarItems.count)
            for i in 0..<maxCount {
                if i < vocabItems.count { combined.append(vocabItems[i]) }
                if i < grammarItems.count { combined.append(grammarItems[i]) }
            }
            return combined
        }
    }
}

/// Installs cleanly as `UNUserNotificationCenter.current().delegate` so foreground preview banners show
/// and notification taps route directly through `AppDependencies.pendingNotificationDeepLink`.
@MainActor
public final class StudyNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let onOpenDeepLink: @MainActor (StudyNotificationDeepLink) -> Void

    public init(onOpenDeepLink: @escaping @MainActor (StudyNotificationDeepLink) -> Void) {
        self.onOpenDeepLink = onOpenDeepLink
        super.init()
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let link = StudyNotificationDeepLink.parse(userInfo: userInfo) {
            Task { @MainActor in
                self.onOpenDeepLink(link)
            }
        }
        completionHandler()
    }
}
