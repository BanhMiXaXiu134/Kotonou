import SwiftUI

/// Cold-launch calligraphic overlay that draws a crisp ink brush stroke around the Kotonou emblem,
/// smoothly morphs the single emblem into its home position via `matchedGeometryEffect`,
/// releases user interaction immediately when morphing begins, and unmounts upon `.completed`.
public struct LaunchOverlayView: View {
    public let coordinator: LaunchTransitionCoordinator
    public let launchNamespace: Namespace.ID
    public var isHomeTargetVisible: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var brushTrim: CGFloat = 0
    @State private var emblemScale: CGFloat = 0.94

    public init(
        coordinator: LaunchTransitionCoordinator,
        launchNamespace: Namespace.ID,
        isHomeTargetVisible: Bool = true
    ) {
        self.coordinator = coordinator
        self.launchNamespace = launchNamespace
        self.isHomeTargetVisible = isHomeTargetVisible
    }

    public var body: some View {
        let isDrawing = coordinator.phase == .drawing
        let isMorphing = coordinator.phase == .morphing
        let usesDissolveOnly = reduceMotion || !isHomeTargetVisible

        ZStack {
            KotoTheme.editorialCanvas
                .ignoresSafeArea()
                .opacity(isMorphing ? 0 : 1)

            SeigaihaPatternView(opacity: 0.045)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .ignoresSafeArea()
                .opacity(isMorphing ? 0 : 1)

            if isDrawing || usesDissolveOnly {
                VStack(spacing: 18) {
                    ZStack {
                        CalligraphicEnsoShape()
                            .trim(from: 0, to: brushTrim)
                            .stroke(
                                KotoTheme.aizomeIndigo.opacity(0.24),
                                style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                            )
                            .frame(width: 112, height: 112)

                        if usesDissolveOnly {
                            KotonouBrandMark(size: .regular)
                        } else {
                            KotonouBrandMark(size: .regular)
                                .matchedGeometryEffect(id: "kotonouBrandEmblem", in: launchNamespace)
                                .scaleEffect(emblemScale)
                        }
                    }

                    Text("日本語・ベトナム語辞典")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .opacity(brushTrim > 0.35 ? 1 : 0)
                }
                .padding(.horizontal, 24)
                .opacity(isMorphing ? 0 : 1)
            }
        }
        .allowsHitTesting(coordinator.blocksInteraction)
        .onAppear {
            if reduceMotion {
                brushTrim = 1
                emblemScale = 1
            } else {
                withAnimation(.easeOut(duration: 0.36)) {
                    brushTrim = 1
                    emblemScale = 1
                }
            }
        }
    }
}

/// Hand-tuned calligraphic *enso* brush arc around the cold-launch lockup.
private struct CalligraphicEnsoShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.44
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(-115),
            endAngle: .degrees(215),
            clockwise: false
        )
        return path
    }
}
