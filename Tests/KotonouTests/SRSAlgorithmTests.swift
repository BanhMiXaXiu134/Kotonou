import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("SRSAlgorithm SM-2 Tests")
struct SRSAlgorithmTests {
    @Test("Good rating interval progression (1d -> 6d -> 15d)")
    func goodIntervalProgression() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let r1 = SRSAlgorithm.schedule(state: SRSState(), rating: .good, now: now)
        #expect(r1.repetitions == 1)
        #expect(r1.intervalDays == 1)
        #expect(r1.easeFactor == 2.5)

        let r2 = SRSAlgorithm.schedule(
            state: SRSState(repetitions: r1.repetitions, intervalDays: r1.intervalDays, easeFactor: r1.easeFactor),
            rating: .good,
            now: now
        )
        #expect(r2.repetitions == 2)
        #expect(r2.intervalDays == 6)
        #expect(r2.easeFactor == 2.5)

        let r3 = SRSAlgorithm.schedule(
            state: SRSState(repetitions: r2.repetitions, intervalDays: r2.intervalDays, easeFactor: r2.easeFactor),
            rating: .good,
            now: now
        )
        #expect(r3.repetitions == 3)
        #expect(r3.intervalDays == 15)
        #expect(r3.easeFactor == 2.5)
    }

    @Test("Again rating resets repetitions and interval")
    func againResetsProgress() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let established = SRSState(repetitions: 4, intervalDays: 20, easeFactor: 2.5)

        let reset = SRSAlgorithm.schedule(state: established, rating: .again, now: now)
        #expect(reset.repetitions == 0)
        #expect(reset.intervalDays == 1)
        #expect(reset.easeFactor == 2.3)
        #expect(reset.nextReviewDate > now)
    }

    @Test("Ease factor never drops below 1.3")
    func easeFactorFloor() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var state = SRSState(repetitions: 2, intervalDays: 6, easeFactor: 1.45)

        for _ in 0..<10 {
            let result = SRSAlgorithm.schedule(state: state, rating: .again, now: now)
            state = SRSState(
                repetitions: result.repetitions,
                intervalDays: result.intervalDays,
                easeFactor: result.easeFactor
            )
            #expect(state.easeFactor >= SRSAlgorithm.minimumEaseFactor)
        }

        #expect(state.easeFactor == 1.3)
    }

    @Test("Easy and Hard ratings adjust interval and ease appropriately")
    func easyAndHardRatings() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let easyFirst = SRSAlgorithm.schedule(state: SRSState(), rating: .easy, now: now)
        #expect(easyFirst.intervalDays == 4)
        #expect(easyFirst.easeFactor == 2.6)

        let hardSecond = SRSAlgorithm.schedule(
            state: SRSState(repetitions: 1, intervalDays: 1, easeFactor: 2.5),
            rating: .hard,
            now: now
        )
        #expect(hardSecond.repetitions == 2)
        #expect(hardSecond.intervalDays == 4)
        #expect(hardSecond.easeFactor == 2.36)

        #expect(SRSAlgorithm.formattedIntervalLabel(days: 6) == "6d")
        #expect(SRSAlgorithm.formattedIntervalLabel(days: 60) == "2mo")
    }
}
