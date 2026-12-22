import Testing
#if SWIFT_PACKAGE
@testable import KotonouKit
#else
@testable import Kotonou
#endif

@Suite("LaunchTransitionCoordinator Tests")
@MainActor
struct LaunchTransitionCoordinatorTests {
    @Test("Transitions .holding -> .unveiling -> .finished, unmounts veil, gates warmup, and enforces cold-launch-only guard")
    func lifecycleTransitionsAndColdLaunchGuard() async {
        let coordinator = LaunchTransitionCoordinator()
        #expect(coordinator.phase == .holding)
        #expect(coordinator.showLaunchOverlay == true)
        #expect(coordinator.blocksInteraction == true)
        #expect(coordinator.hasCompletedLaunch == false)
        #expect(coordinator.hasCompletedColdLaunch == false)

        coordinator.markAppReady()
        coordinator.advanceToUnveil(reduceMotion: false)
        #expect(coordinator.phase == .unveiling)
        #expect(coordinator.showLaunchOverlay == true)
        #expect(coordinator.blocksInteraction == false)
        #expect(coordinator.hasCompletedLaunch == false)

        coordinator.finish()
        #expect(coordinator.phase == .finished)
        #expect(coordinator.showLaunchOverlay == false)
        #expect(coordinator.hasCompletedLaunch == true)
        #expect(coordinator.hasCompletedColdLaunch == true)

        // Re-invoking beginIfNeeded after completion must NOT replay .holding
        coordinator.beginIfNeeded(isAppReady: true, reduceMotion: false)
        #expect(coordinator.phase == .finished)
        #expect(coordinator.showLaunchOverlay == false)
    }

    @Test("Deep-link launch shortens hold duration and Reduce Motion dissolves swiftly to .finished")
    func deepLinkHoldAndReduceMotionDissolve() async throws {
        #expect(LaunchTransitionCoordinator.holdDuration(isDeepLink: true, reduceMotion: false) == .milliseconds(50))
        #expect(LaunchTransitionCoordinator.holdDuration(isDeepLink: false, reduceMotion: false) == .milliseconds(140))
        #expect(LaunchTransitionCoordinator.unveilDuration(reduceMotion: true) == .milliseconds(150))
        #expect(LaunchTransitionCoordinator.unveilDuration(reduceMotion: false) == .milliseconds(300))

        let coordinator = LaunchTransitionCoordinator()
        coordinator.beginIfNeeded(isAppReady: true, reduceMotion: true, isDeepLink: true)
        try await Task.sleep(for: .milliseconds(450))
        #expect(coordinator.phase == .finished)
        #expect(coordinator.showLaunchOverlay == false)
        #expect(coordinator.hasCompletedLaunch == true)
        #expect(coordinator.hasCompletedColdLaunch == true)
    }
}
