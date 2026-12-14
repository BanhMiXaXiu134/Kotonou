import SwiftUI

/// Quiet Kyoto Sumi & Washi editorial canvas backdrop designed for crisp typography
/// and subtle natural refraction beneath floating Liquid Glass controls.
public struct AmbientCanvasView: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        ZStack {
            KotoTheme.editorialCanvas

            if colorScheme == .dark {
                // Sumi & Moonlit Cedar: quiet vertical gradient with subtle top moonlit wash (zero neon)
                LinearGradient(
                    colors: [
                        Color(red: 0.082, green: 0.094, blue: 0.129), // #151821
                        Color(red: 0.055, green: 0.063, blue: 0.078), // #0E1014
                        Color(red: 0.047, green: 0.055, blue: 0.071)  // #0C0E12
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [
                        Color.white.opacity(0.025),
                        Color.clear
                    ],
                    center: .top,
                    startRadius: 10,
                    endRadius: 420
                )
            } else {
                // Warm Washi & Aizome: gentle top-to-bottom natural paper tone
                LinearGradient(
                    colors: [
                        Color(red: 0.980, green: 0.973, blue: 0.953), // #FAF8F3
                        Color(red: 0.965, green: 0.957, blue: 0.933), // #F6F4EE
                        Color(red: 0.949, green: 0.937, blue: 0.906)  // #F2EFE7
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
    }
}
