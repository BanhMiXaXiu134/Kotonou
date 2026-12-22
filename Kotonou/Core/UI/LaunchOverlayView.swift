import SwiftUI

/// Zero-stutter GPU-only "Paper & Ink Unveil" cold-launch veil.
/// Matches `UILaunchScreen`'s `LaunchBackground` pixel-for-pixel in Light & Dark mode,
/// contains zero Metal blur, zero `.glassEffect`, zero path `trim`, and zero cross-hierarchy `matchedGeometryEffect`.
public struct LaunchOverlayView: View {
    public let coordinator: LaunchTransitionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(coordinator: LaunchTransitionCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        let isUnveiling = coordinator.phase == .unveiling

        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()
                .opacity(isUnveiling ? 0 : 1)

            VStack(spacing: 12) {
                Text("言能")
                    .font(KotoTheme.minchoFont(size: 54, weight: .bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .tracking(2.0)

                Text("KOTONOU")
                    .font(.caption2.weight(.semibold))
                    .tracking(3.2)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }
            .scaleEffect(isUnveiling && !reduceMotion ? 1.06 : 1.0)
            .opacity(isUnveiling ? 0 : 1)
        }
        .allowsHitTesting(coordinator.blocksInteraction)
        .accessibilityHidden(isUnveiling)
    }
}
