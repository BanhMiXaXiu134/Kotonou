import Foundation
import Observation
import SwiftUI

/// Coordinates the zero-stutter GPU-only "Paper & Ink Unveil" cold-launch lifecycle:
/// `.holding` (opaque veil settles shaders underneath) → `.unveiling` (zoom-through dissolve) → `.finished` (unmounted + warmup gate).
@MainActor
@Observable
public final class LaunchTransitionCoordinator {
    public enum Phase: Equatable, Sendable {
        case holding
        case unveiling
        case finished
    }

    public private(set) var phase: Phase = .holding
    public private(set) var hasCompletedColdLaunch: Bool = false
    public private(set) var isDeepLinkLaunch: Bool = false
    public private(set) var isAppReady: Bool = false
    public private(set) var minimumBeatElapsed: Bool = false

    @ObservationIgnored
    private var hasStarted: Bool = false
    @ObservationIgnored
    private var prefersReducedMotion: Bool = false
    @ObservationIgnored
    private var beatTask: Task<Void, Never>?
    @ObservationIgnored
    private var completionTask: Task<Void, Never>?

    public init() {}

    /// Warmup gate: stays `false` until the veil has completely unmounted so frames 0–27 stay locked.
    public var hasCompletedLaunch: Bool {
        phase == .finished
    }

    /// Remains `true` only until the veil finishes dissolving and unmounts.
    public var showLaunchOverlay: Bool {
        phase != .finished
    }

    /// Immediately yields touch/pointer events to the live UI once `.unveiling` begins.
    public var blocksInteraction: Bool {
        phase == .holding
    }

    /// Pure testable hold duration helper.
    public static func holdDuration(isDeepLink: Bool, reduceMotion: Bool) -> Duration {
        if isDeepLink { return .milliseconds(50) }
        if reduceMotion { return .milliseconds(80) }
        return .milliseconds(140)
    }

    /// Pure testable unveil dissolve duration helper.
    public static func unveilDuration(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(150) : .milliseconds(300)
    }

    public func beginIfNeeded(isAppReady: Bool, reduceMotion: Bool, isDeepLink: Bool = false) {
        self.prefersReducedMotion = reduceMotion
        if isDeepLink {
            self.isDeepLinkLaunch = true
        }
        if isAppReady {
            self.isAppReady = true
        }
        guard !hasStarted else {
            tryAdvanceIfReady()
            return
        }
        hasStarted = true

        if hasCompletedColdLaunch {
            phase = .finished
            return
        }

        let hold = Self.holdDuration(isDeepLink: self.isDeepLinkLaunch, reduceMotion: reduceMotion)
        beatTask = Task { [weak self] in
            try? await Task.sleep(for: hold)
            guard let self, !Task.isCancelled else { return }
            self.minimumBeatElapsed = true
            self.tryAdvanceIfReady()
        }
    }

    public func markDeepLinkLaunch() {
        isDeepLinkLaunch = true
        guard phase == .holding else { return }
        if isAppReady {
            beatTask?.cancel()
            beatTask = nil
            minimumBeatElapsed = true
            advanceToUnveil(reduceMotion: prefersReducedMotion)
        } else if hasStarted {
            beatTask?.cancel()
            beatTask = Task { [weak self] in
                try? await Task.sleep(for: Self.holdDuration(isDeepLink: true, reduceMotion: self?.prefersReducedMotion ?? false))
                guard let self, !Task.isCancelled else { return }
                self.minimumBeatElapsed = true
                self.tryAdvanceIfReady()
            }
        }
    }

    public func markAppReady() {
        isAppReady = true
        tryAdvanceIfReady()
    }

    public func updateReduceMotion(_ reduceMotion: Bool) {
        prefersReducedMotion = reduceMotion
    }

    public func advanceToUnveil(reduceMotion: Bool) {
        guard phase == .holding else { return }
        prefersReducedMotion = reduceMotion
        beatTask?.cancel()
        beatTask = nil

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.15)) {
                phase = .unveiling
            }
        } else {
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)) {
                phase = .unveiling
            }
        }
        scheduleCompletion(after: Self.unveilDuration(reduceMotion: reduceMotion))
    }

    public func finish() {
        beatTask?.cancel()
        beatTask = nil
        completionTask?.cancel()
        completionTask = nil
        phase = .finished
        hasCompletedColdLaunch = true
    }

    public func complete() {
        finish()
    }

    private func tryAdvanceIfReady() {
        guard phase == .holding, isAppReady, minimumBeatElapsed else { return }
        advanceToUnveil(reduceMotion: prefersReducedMotion)
    }

    private func scheduleCompletion(after delay: Duration) {
        completionTask?.cancel()
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.finish()
        }
    }
}
