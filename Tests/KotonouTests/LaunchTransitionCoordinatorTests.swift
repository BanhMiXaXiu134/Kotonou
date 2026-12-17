import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("LaunchTransitionCoordinator Tests")
@MainActor
struct LaunchTransitionCoordinatorTests {
    @Test("Transitions .drawing -> .morphing -> .completed, unmounts overlay, and enforces cold-launch-only replay guard")
    func lifecycleTransitionsAndColdLaunchGuard() async {
        let coordinator = LaunchTransitionCoordinator()
        #expect(coordinator.phase == .drawing)
        #expect(coordinator.showLaunchOverlay == true)
        #expect(coordinator.blocksInteraction == true)
        #expect(coordinator.isEmblemDocked == false)
        #expect(coordinator.hasCompletedColdLaunch == false)

        // Advance into morphing manually / via ready trigger
        coordinator.markAppReady()
        coordinator.advanceToMorph(reduceMotion: false)
        #expect(coordinator.phase == .morphing)
        #expect(coordinator.showLaunchOverlay == true)
        #expect(coordinator.blocksInteraction == false)
        #expect(coordinator.isEmblemDocked == true)

        coordinator.complete()
        #expect(coordinator.phase == .completed)
        #expect(coordinator.showLaunchOverlay == false)
        #expect(coordinator.hasCompletedColdLaunch == true)

        // Re-invoking beginIfNeeded after completion must NOT replay .drawing
        coordinator.beginIfNeeded(isAppReady: true, reduceMotion: false)
        #expect(coordinator.phase == .completed)
        #expect(coordinator.showLaunchOverlay == false)
    }

    @Test("Reduce Motion dissolves swiftly from ready state to .completed")
    func reduceMotionDissolve() async throws {
        let coordinator = LaunchTransitionCoordinator()
        coordinator.beginIfNeeded(isAppReady: true, reduceMotion: true)
        try await Task.sleep(for: .milliseconds(550))
        #expect(coordinator.phase == .completed)
        #expect(coordinator.showLaunchOverlay == false)
        #expect(coordinator.hasCompletedColdLaunch == true)
    }
}
