import Foundation

public enum SRSRating: Int, CaseIterable, Identifiable, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .again: return "Lại"
        case .hard: return "Khó"
        case .good: return "Tốt"
        case .easy: return "Dễ"
        }
    }
}

public struct SRSState: Equatable, Sendable {
    public let repetitions: Int
    public let intervalDays: Int
    public let easeFactor: Double

    public init(repetitions: Int = 0, intervalDays: Int = 0, easeFactor: Double = 2.5) {
        self.repetitions = repetitions
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
    }
}

public struct SRSReviewResult: Equatable, Sendable {
    public let repetitions: Int
    public let intervalDays: Int
    public let easeFactor: Double
    public let nextReviewDate: Date

    public init(repetitions: Int, intervalDays: Int, easeFactor: Double, nextReviewDate: Date) {
        self.repetitions = repetitions
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.nextReviewDate = nextReviewDate
    }
}

/// Pure SM-2 Spaced Repetition System scheduler.
public enum SRSAlgorithm {
    public static let minimumEaseFactor: Double = 1.3
    public static let defaultEaseFactor: Double = 2.5

    public static func schedule(
        state: SRSState,
        rating: SRSRating,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SRSReviewResult {
        let clampedEF = max(minimumEaseFactor, state.easeFactor)
        let newRepetitions: Int
        let newIntervalDays: Int
        let newEaseFactor: Double

        switch rating {
        case .again:
            // Reset streak and interval back to 1 day; penalize ease factor
            newRepetitions = 0
            newIntervalDays = 1
            newEaseFactor = max(minimumEaseFactor, clampedEF - 0.20)

        case .hard:
            newRepetitions = state.repetitions + 1
            newEaseFactor = max(minimumEaseFactor, clampedEF - 0.14)
            switch newRepetitions {
            case 1:
                newIntervalDays = 1
            case 2:
                newIntervalDays = 4
            default:
                newIntervalDays = max(1, Int((Double(max(1, state.intervalDays)) * 1.2).rounded()))
            }

        case .good:
            newRepetitions = state.repetitions + 1
            // SM-2 formula for q = 4 yields delta = 0.0
            newEaseFactor = clampedEF
            switch newRepetitions {
            case 1:
                newIntervalDays = 1
            case 2:
                newIntervalDays = 6
            default:
                newIntervalDays = max(1, Int((Double(max(1, state.intervalDays)) * newEaseFactor).rounded()))
            }

        case .easy:
            newRepetitions = state.repetitions + 1
            newEaseFactor = max(minimumEaseFactor, clampedEF + 0.10)
            switch newRepetitions {
            case 1:
                newIntervalDays = 4
            case 2:
                newIntervalDays = 10
            default:
                newIntervalDays = max(1, Int((Double(max(1, state.intervalDays)) * newEaseFactor * 1.3).rounded()))
            }
        }

        let nextDate = calendar.date(byAdding: .day, value: newIntervalDays, to: now) ?? now
        return SRSReviewResult(
            repetitions: newRepetitions,
            intervalDays: newIntervalDays,
            easeFactor: (newEaseFactor * 100).rounded() / 100,
            nextReviewDate: nextDate
        )
    }

    public static func formattedIntervalLabel(days: Int) -> String {
        if days < 30 {
            return "\(days)d"
        } else if days < 365 {
            let months = max(1, Int((Double(days) / 30.0).rounded()))
            return "\(months)mo"
        } else {
            let years = max(1, Int((Double(days) / 365.0).rounded()))
            return "\(years)y"
        }
    }
}
