import Foundation
import Observation

public enum DailyKanjiQuizMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case meaning
    case reading

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .meaning: return "Đọc nghĩa"
        case .reading: return "Âm đọc"
        }
    }
}

public struct DailyKanjiOption: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let label: String

    public init(id: Int, label: String) {
        self.id = id
        self.label = label
    }
}

public struct DailyKanjiPersistedState: Codable, Equatable, Sendable {
    public var dayKey: String
    public var kanjiID: Int64
    public var selectedOptionID: Int?
    public var isAnswered: Bool
    public var isCorrect: Bool
    public var streakCount: Int
    public var lastCompletedDayKey: String?
    public var completedKanjiIDs: [Int64]
    public var bonusRoundSeed: UInt64
    public var mode: DailyKanjiQuizMode

    public init(
        dayKey: String,
        kanjiID: Int64 = 0,
        selectedOptionID: Int? = nil,
        isAnswered: Bool = false,
        isCorrect: Bool = false,
        streakCount: Int = 0,
        lastCompletedDayKey: String? = nil,
        completedKanjiIDs: [Int64] = [],
        bonusRoundSeed: UInt64 = 1,
        mode: DailyKanjiQuizMode = .meaning
    ) {
        self.dayKey = dayKey
        self.kanjiID = kanjiID
        self.selectedOptionID = selectedOptionID
        self.isAnswered = isAnswered
        self.isCorrect = isCorrect
        self.streakCount = streakCount
        self.lastCompletedDayKey = lastCompletedDayKey
        self.completedKanjiIDs = completedKanjiIDs
        self.bonusRoundSeed = bonusRoundSeed
        self.mode = mode
    }
}

/// Deterministic Daily Kanji quiz & streak store persisted in `UserDefaults`.
/// Selection relies exclusively on a stable 64-bit FNV-1a + SplitMix64 hash of `dayKey` UTF-8 bytes
/// so pulls-to-refresh, tab switches, and app relaunches always surface the identical Kanji all day.
@MainActor
@Observable
public final class DailyKanjiStore {
    public nonisolated static let defaultStorageKey = "kotonou.daily_kanji.state_v1"

    public private(set) var state: DailyKanjiPersistedState
    public private(set) var dailyKanji: KanjiEntry?
    public private(set) var dailyOptions: [DailyKanjiOption] = []
    public private(set) var dailyCorrectOptionID: Int = 0
    public private(set) var dailyExample: ExampleSentence?

    // Separate Bonus Round state (never overwrites today's locked daily Kanji)
    public private(set) var isBonusMode: Bool = false
    public private(set) var bonusKanji: KanjiEntry?
    public private(set) var bonusOptions: [DailyKanjiOption] = []
    public private(set) var bonusCorrectOptionID: Int = 0
    public private(set) var bonusExample: ExampleSentence?
    public private(set) var bonusSelectedOptionID: Int?
    public private(set) var bonusIsAnswered: Bool = false
    public private(set) var bonusIsCorrect: Bool = false

    public private(set) var isLoading: Bool = false

    private let defaults: UserDefaults
    private let storageKey: String
    private var cachedPool: [KanjiEntry] = []
    private var loadedTargetLevel: Int?

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = DailyKanjiStore.defaultStorageKey,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.defaults = userDefaults
        self.storageKey = storageKey
        let todayKey = Self.dayKey(for: now, calendar: calendar)
        if let data = userDefaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(DailyKanjiPersistedState.self, from: data) {
            self.state = decoded
        } else {
            self.state = DailyKanjiPersistedState(dayKey: todayKey)
        }
        applyRolloverIfNeeded(now: now, calendar: calendar)
    }

    // MARK: - Active Card Projections

    public var activeKanji: KanjiEntry? {
        isBonusMode ? bonusKanji : dailyKanji
    }

    public var activeOptions: [DailyKanjiOption] {
        isBonusMode ? bonusOptions : dailyOptions
    }

    public var activeCorrectOptionID: Int {
        isBonusMode ? bonusCorrectOptionID : dailyCorrectOptionID
    }

    public var activeSelectedOptionID: Int? {
        isBonusMode ? bonusSelectedOptionID : state.selectedOptionID
    }

    public var activeIsAnswered: Bool {
        isBonusMode ? bonusIsAnswered : state.isAnswered
    }

    public var activeIsCorrect: Bool {
        isBonusMode ? bonusIsCorrect : state.isCorrect
    }

    public var activeExample: ExampleSentence? {
        isBonusMode ? bonusExample : dailyExample
    }

    public var streakCount: Int {
        state.streakCount
    }

    public var isDailyCompleted: Bool {
        state.isAnswered
    }

    // MARK: - Deterministic Day Hash

    public nonisolated static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public nonisolated static func previousDayKey(before date: Date, calendar: Calendar = .current) -> String {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: date) ?? date.addingTimeInterval(-86_400)
        return dayKey(for: yesterday, calendar: calendar)
    }

    /// 64-bit FNV-1a over UTF-8 bytes combined with SplitMix64 avalanche for deterministic multiplatform seeding.
    public nonisolated static func stableDayHash(_ key: String, salt: UInt64 = 0) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        var z = hash ^ salt &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    // MARK: - Lifecycle & Hydration

    public func checkMidnightRolloverIfNeeded(
        now: Date = Date(),
        calendar: Calendar = .current,
        database: DictionaryDatabase? = nil,
        targetLevel: Int = 5
    ) async {
        let rolledOver = applyRolloverIfNeeded(now: now, calendar: calendar)
        if rolledOver || dailyKanji == nil {
            if let database {
                await loadOrRefreshToday(database: database, targetLevel: targetLevel, now: now, calendar: calendar)
            }
        }
    }

    @discardableResult
    public func applyRolloverIfNeeded(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let todayKey = Self.dayKey(for: now, calendar: calendar)
        let yesterdayKey = Self.previousDayKey(before: now, calendar: calendar)
        guard state.dayKey != todayKey else { return false }

        if state.lastCompletedDayKey != todayKey && state.lastCompletedDayKey != yesterdayKey {
            state.streakCount = 0
        }
        state.dayKey = todayKey
        state.kanjiID = 0
        state.selectedOptionID = nil
        state.isAnswered = false
        state.isCorrect = false

        isBonusMode = false
        bonusKanji = nil
        bonusOptions = []
        bonusExample = nil
        bonusSelectedOptionID = nil
        bonusIsAnswered = false
        bonusIsCorrect = false

        dailyKanji = nil
        dailyOptions = []
        dailyExample = nil

        persist()
        return true
    }

    public func loadOrRefreshToday(
        database: DictionaryDatabase,
        targetLevel: Int,
        preferredLiterals: [String] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        _ = applyRolloverIfNeeded(now: now, calendar: calendar)

        if dailyKanji != nil && loadedTargetLevel == targetLevel && state.kanjiID != 0 {
            return
        }

        isLoading = true
        defer { isLoading = false }

        let pool = (try? await database.fetchKanjiForQuiz(
            targetJLPT: targetLevel,
            preferredLiterals: preferredLiterals,
            limit: 100
        )) ?? []
        cachedPool = pool
        loadedTargetLevel = targetLevel

        await hydrateFromPool(pool, targetLevel: targetLevel, database: database)
    }

    /// Pure in-memory hydration helper (testable without SQLite bundle calls).
    public func hydrateFromPool(
        _ pool: [KanjiEntry],
        targetLevel: Int,
        database: DictionaryDatabase? = nil
    ) async {
        cachedPool = pool
        loadedTargetLevel = targetLevel
        guard let question = buildSnapshot(
            from: pool,
            mode: state.mode,
            dayKey: state.dayKey,
            salt: UInt64(targetLevel) &* 7_919,
            lockedKanjiID: state.kanjiID > 0 ? state.kanjiID : nil
        ) else {
            return
        }

        dailyKanji = question.kanji
        dailyOptions = question.options
        dailyCorrectOptionID = question.correctOptionID
        if state.kanjiID != question.kanji.id {
            state.kanjiID = question.kanji.id
            persist()
        }

        if let database {
            dailyExample = await fetchConciseExample(for: question.kanji.literal, database: database)
        }
    }

    // MARK: - Actions

    public func submitAnswer(optionID: Int, now: Date = Date(), calendar: Calendar = .current) {
        _ = applyRolloverIfNeeded(now: now, calendar: calendar)

        if isBonusMode {
            guard !bonusIsAnswered else { return }
            bonusSelectedOptionID = optionID
            bonusIsAnswered = true
            bonusIsCorrect = (optionID == bonusCorrectOptionID)
            StudyStampStore.shared.recordStudyToday(now: now)
            return
        }

        guard !state.isAnswered else { return }
        let todayKey = Self.dayKey(for: now, calendar: calendar)
        let yesterdayKey = Self.previousDayKey(before: now, calendar: calendar)
        let correct = (optionID == dailyCorrectOptionID)

        state.selectedOptionID = optionID
        state.isAnswered = true
        state.isCorrect = correct

        if state.kanjiID > 0 && !state.completedKanjiIDs.contains(state.kanjiID) {
            state.completedKanjiIDs.append(state.kanjiID)
            if state.completedKanjiIDs.count > 365 {
                state.completedKanjiIDs.removeFirst(state.completedKanjiIDs.count - 365)
            }
        }

        if state.lastCompletedDayKey != todayKey {
            if state.lastCompletedDayKey == yesterdayKey {
                state.streakCount += 1
            } else {
                state.streakCount = 1
            }
            state.lastCompletedDayKey = todayKey
        }

        persist()
        StudyStampStore.shared.recordStudyToday(now: now)
    }

    public func setMode(_ mode: DailyKanjiQuizMode) async {
        guard state.mode != mode else { return }
        state.mode = mode
        persist()
        if !cachedPool.isEmpty {
            if isBonusMode, let bonusKanji {
                if let rebuilt = buildSnapshot(
                    from: cachedPool,
                    mode: mode,
                    dayKey: state.dayKey,
                    salt: state.bonusRoundSeed &+ 1_000_003,
                    lockedKanjiID: bonusKanji.id
                ) {
                    self.bonusOptions = rebuilt.options
                    self.bonusCorrectOptionID = rebuilt.correctOptionID
                }
            } else {
                await hydrateFromPool(cachedPool, targetLevel: loadedTargetLevel ?? 5, database: nil)
            }
        }
    }

    public func startBonusRound(database: DictionaryDatabase?, targetLevel: Int) async {
        state.bonusRoundSeed &+= 1
        persist()

        if cachedPool.isEmpty, let database {
            cachedPool = (try? await database.fetchKanjiForQuiz(targetJLPT: targetLevel, limit: 100)) ?? []
        }

        let candidatePool = cachedPool.filter { $0.id != dailyKanji?.id }
        let poolToUse = candidatePool.count >= 4 ? candidatePool : cachedPool
        guard let snap = buildSnapshot(
            from: poolToUse,
            mode: state.mode,
            dayKey: state.dayKey,
            salt: state.bonusRoundSeed &* 131_071,
            lockedKanjiID: nil
        ) else {
            return
        }

        isBonusMode = true
        bonusKanji = snap.kanji
        bonusOptions = snap.options
        bonusCorrectOptionID = snap.correctOptionID
        bonusSelectedOptionID = nil
        bonusIsAnswered = false
        bonusIsCorrect = false
        if let database {
            bonusExample = await fetchConciseExample(for: snap.kanji.literal, database: database)
        } else {
            bonusExample = nil
        }
    }

    public func returnToToday() {
        isBonusMode = false
    }

    // MARK: - Snapshot & Helpers

    private struct QuizSnapshot {
        let kanji: KanjiEntry
        let options: [DailyKanjiOption]
        let correctOptionID: Int
    }

    private func buildSnapshot(
        from pool: [KanjiEntry],
        mode: DailyKanjiQuizMode,
        dayKey: String,
        salt: UInt64,
        lockedKanjiID: Int64?
    ) -> QuizSnapshot? {
        let validPool = pool.filter { entry in
            !entry.cleanMeaningVi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !entry.hanViet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard validPool.count >= 4 else { return nil }

        var rngState = Self.stableDayHash(dayKey, salt: salt)
        func nextRandom() -> UInt64 {
            rngState &+= 0x9E37_79B9_7F4A_7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        // Order deterministically by hash (never randomized Swift Hasher).
        let sorted = validPool.sorted { $0.id < $1.id }
        let targetKanji: KanjiEntry
        if let lockedKanjiID, let existing = sorted.first(where: { $0.id == lockedKanjiID }) {
            targetKanji = existing
        } else {
            let pickIdx = Int(nextRandom() % UInt64(sorted.count))
            targetKanji = sorted[pickIdx]
        }

        let effectiveMode: DailyKanjiQuizMode = (mode == .reading && (targetKanji.onyomi + targetKanji.kunyomi).isEmpty)
            ? .meaning
            : mode

        let answerLabel = optionLabel(for: targetKanji, mode: effectiveMode)
        guard !answerLabel.isEmpty else { return nil }

        var distractorPool = sorted.filter { $0.id != targetKanji.id }
        for i in stride(from: distractorPool.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            distractorPool.swapAt(i, j)
        }

        var usedLabels = Set<String>([answerLabel])
        var labels: [String] = [answerLabel]
        for candidate in distractorPool {
            let label = optionLabel(for: candidate, mode: effectiveMode)
            if !label.isEmpty && usedLabels.insert(label).inserted {
                labels.append(label)
                if labels.count == 4 { break }
            }
        }

        guard labels.count == 4 else { return nil }

        // Assign deterministic option IDs (0..<4) after shuffling options.
        for i in stride(from: labels.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            labels.swapAt(i, j)
        }

        let options = labels.enumerated().map { DailyKanjiOption(id: $0.offset, label: $0.element) }
        let correctID = options.first(where: { $0.label == answerLabel })?.id ?? 0
        return QuizSnapshot(kanji: targetKanji, options: options, correctOptionID: correctID)
    }

    private func optionLabel(for entry: KanjiEntry, mode: DailyKanjiQuizMode) -> String {
        switch mode {
        case .reading:
            let on = entry.onyomi.first
            let kun = entry.kunyomi.first
            if let on, let kun {
                return "\(on) · \(kun)"
            }
            return on ?? kun ?? entry.hanViet.uppercased()

        case .meaning:
            let clean = entry.cleanMeaningVi
                .split(separator: ";").first.map(String.init)?
                .split(separator: ",").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? entry.cleanMeaningVi
            return "\(entry.hanViet.uppercased()) · \(clean)"
        }
    }

    private func fetchConciseExample(for literal: String, database: DictionaryDatabase) async -> ExampleSentence? {
        if let compound = try? await database.fetchCompoundWords(forKanji: literal, limit: 1).first {
            return (try? await database.fetchExamples(forVocab: compound, limit: 1))?.first
        }
        return (try? await database.searchExamples(query: literal, limit: 1))?.first
    }

    private func persist() {
        if let encoded = try? JSONEncoder().encode(state) {
            defaults.set(encoded, forKey: storageKey)
        }
    }
}
