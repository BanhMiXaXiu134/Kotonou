import Foundation

public struct DailyKanjiQuizQuestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let entry: KanjiEntry
    public let promptSubtitle: String
    public let options: [String]
    public let correctIndex: Int

    public init(entry: KanjiEntry, promptSubtitle: String, options: [String], correctIndex: Int) {
        self.id = "\(entry.literal)-\(correctIndex)-\(options.joined())"
        self.entry = entry
        self.promptSubtitle = promptSubtitle
        self.options = options
        self.correctIndex = correctIndex
    }
}

/// Deterministic daily Kanji multiple-choice quiz generator supporting replay rounds.
public enum DailyKanjiQuizGenerator {
    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    public static func generate(
        from pool: [KanjiEntry],
        questionCount: Int = 4,
        date: Date = Date(),
        roundOffset: Int = 0
    ) -> [DailyKanjiQuizQuestion] {
        let validPool = pool.filter {
            !$0.hanViet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.cleanMeaningVi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard validPool.count >= 4 else { return [] }

        let cal = Calendar(identifier: .gregorian)
        let day = cal.ordinality(of: .day, in: .year, for: date) ?? 1
        let year = cal.component(.year, from: date)
        var rng = SplitMix64(state: UInt64(year * 1000 + day * 37 + roundOffset * 131 + 17))

        var shuffled = validPool
        for i in stride(from: shuffled.count - 1, through: 1, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            shuffled.swapAt(i, j)
        }

        let targetCount = min(questionCount, shuffled.count)
        var questions: [DailyKanjiQuizQuestion] = []
        questions.reserveCapacity(targetCount)

        for idx in 0..<targetCount {
            let target = shuffled[idx]
            let askReading = idx.isMultiple(of: 2)
                ? false
                : !(target.onyomi + target.kunyomi).isEmpty

            let answerLabel: String
            let subtitle: String
            if askReading, let reading = (target.kunyomi.first ?? target.onyomi.first) {
                answerLabel = reading
                subtitle = "Chọn âm đọc đúng (\(target.hanViet))"
            } else {
                answerLabel = formattedMeaningLabel(for: target)
                subtitle = "Chọn âm Hán-Việt & nghĩa đúng"
            }

            var optionSet = Set<String>([answerLabel])
            var distractors: [String] = []
            for candidate in shuffled where candidate.literal != target.literal {
                let candidateLabel: String
                if askReading {
                    guard let r = candidate.kunyomi.first ?? candidate.onyomi.first else { continue }
                    candidateLabel = r
                } else {
                    candidateLabel = formattedMeaningLabel(for: candidate)
                }
                if !candidateLabel.isEmpty && optionSet.insert(candidateLabel).inserted {
                    distractors.append(candidateLabel)
                    if distractors.count == 3 { break }
                }
            }

            guard distractors.count == 3 else { continue }
            var options = distractors + [answerLabel]
            for i in stride(from: options.count - 1, through: 1, by: -1) {
                let j = Int(rng.next() % UInt64(i + 1))
                options.swapAt(i, j)
            }
            let correctIdx = options.firstIndex(of: answerLabel) ?? 0
            questions.append(
                DailyKanjiQuizQuestion(
                    entry: target,
                    promptSubtitle: subtitle,
                    options: options,
                    correctIndex: correctIdx
                )
            )
        }

        return questions
    }

    private static func formattedMeaningLabel(for entry: KanjiEntry) -> String {
        let shortMeaning = entry.cleanMeaningVi
            .split(separator: ";").first.map(String.init)?
            .split(separator: ",").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? entry.cleanMeaningVi
        return "\(entry.hanViet.uppercased()) · \(shortMeaning)"
    }
}
