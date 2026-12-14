import SwiftUI

/// Non-blocking 0.85s cold-launch Nintendo/Atlus boot animation featuring a spring wordmark reveal
/// and vermilion 「言能」 Hanko stamp slam before dissolving into `RootView`.
public struct BootSplashView: View {
    public let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showWordmark = false
    @State private var stampSlammed = false
    @State private var fadingOut = false

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    public var body: some View {
        ZStack {
            KotoTheme.editorialCanvas
                .ignoresSafeArea()

            VStack(spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Kotonou")
                        .font(.system(size: 38, weight: .black, design: .rounded))
                        .tracking(-0.8)
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .opacity(showWordmark ? 1 : 0)
                        .offset(y: showWordmark || reduceMotion ? 0 : 12)

                    Text("言能")
                        .font(KotoTheme.minchoFont(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            KotoTheme.hanVietAccent,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.65), lineWidth: 1.5)
                        )
                        .rotationEffect(.degrees(stampSlammed ? -3.5 : 4.0))
                        .scaleEffect(stampSlammed ? 1.0 : (reduceMotion ? 1.0 : 1.35))
                        .opacity(stampSlammed ? 1 : 0)
                }

                Text("TỪ ĐIỂN NHẬT · VIỆT")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2.2)
                    .foregroundStyle(KotoTheme.inkTertiary)
                    .opacity(showWordmark ? 1 : 0)
            }
        }
        .opacity(fadingOut ? 0 : 1)
        .allowsHitTesting(!fadingOut)
        .task {
            if reduceMotion {
                showWordmark = true
                stampSlammed = true
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(.easeOut(duration: 0.18)) { fadingOut = true }
                try? await Task.sleep(for: .milliseconds(180))
                onFinish()
                return
            }

            withAnimation(Motion.nintendoSnap) {
                showWordmark = true
            }
            try? await Task.sleep(for: .milliseconds(160))

            withAnimation(.spring(response: 0.24, dampingFraction: 0.56)) {
                stampSlammed = true
            }
            HapticService.impact(.heavy)

            try? await Task.sleep(for: .milliseconds(480))
            withAnimation(.easeOut(duration: 0.20)) {
                fadingOut = true
            }
            try? await Task.sleep(for: .milliseconds(210))
            onFinish()
        }
    }
}
