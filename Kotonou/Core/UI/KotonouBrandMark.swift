import SwiftUI

/// Reusable brand lockup for **Kotonou (言能)** pairing clean editorial typography
/// with a carved Cinnabar Vermilion Hanko pill.
public struct KotonouBrandMark: View {
    public enum Size {
        case compact
        case regular
    }

    public var size: Size

    public init(size: Size = .compact) {
        self.size = size
    }

    public var body: some View {
        HStack(spacing: size == .compact ? 7 : 10) {
            Text("Kotonou")
                .font(.system(
                    size: size == .compact ? 18 : 26,
                    weight: .bold,
                    design: .serif
                ))
                .tracking(-0.3)
                .foregroundStyle(KotoTheme.inkPrimary)

            Text("言能")
                .font(.custom("Hiragino Mincho ProN", size: size == .compact ? 11.5 : 15))
                .fontWeight(.bold)
                .tracking(0.8)
                .foregroundStyle(Color(red: 0.961, green: 0.949, blue: 0.918)) // #F5F2EA
                .padding(.horizontal, size == .compact ? 6.5 : 8.5)
                .padding(.vertical, size == .compact ? 2.5 : 3.5)
                .background(
                    Color(red: 0.788, green: 0.231, blue: 0.169), // #C93B2B Cinnabar Vermilion
                    in: RoundedRectangle(cornerRadius: size == .compact ? 5 : 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size == .compact ? 5 : 6, style: .continuous)
                        .strokeBorder(Color(red: 0.961, green: 0.949, blue: 0.918).opacity(0.65), lineWidth: 0.8)
                        .padding(1.2)
                )
                .rotationEffect(.degrees(-3))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kotonou 言能")
    }
}
