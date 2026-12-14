import SwiftUI

/// Interactive 3D spring flip flashcard styled with Liquid Glass and subtle Seigaiha texture.
public struct FlashcardFlipView: View {
    public let item: SavedItem
    @Binding public var isFlipped: Bool
    public let showFuriganaOnFront: Bool

    @Environment(SpeechService.self) private var speechService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        item: SavedItem,
        isFlipped: Binding<Bool>,
        showFuriganaOnFront: Bool
    ) {
        self.item = item
        self._isFlipped = isFlipped
        self.showFuriganaOnFront = showFuriganaOnFront
    }

    private var speechText: String {
        if item.entryType == .vocab && !item.headword.isEmpty {
            return item.headword
        }
        return !item.reading.isEmpty ? item.reading : item.headword
    }

    private var isSpeakingCard: Bool {
        speechService.isSpeaking(speechText) || speechService.isSpeaking(item.reading)
    }

    public var body: some View {
        ZStack {
            frontFace
                .opacity(isFlipped ? 0 : 1)
                .rotation3DEffect(.degrees(isFlipped ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.45)

            backFace
                .opacity(isFlipped ? 1 : 0)
                .rotation3DEffect(.degrees(isFlipped ? 0 : -180), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
        }
        .frame(maxWidth: 460)
        .frame(minHeight: 280)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: isFlipped)
        #endif
        .onTapGesture {
            HapticService.impact(.light)
            withAnimation(reduceMotion ? nil : Motion.fluid) {
                isFlipped.toggle()
            }
        }
    }

    private var frontFace: some View {
        ZStack {
            SeigaihaPatternView(opacity: 0.04)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

            VStack(spacing: 16) {
                HStack {
                    Text(item.entryType.displayTitle)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.25))

                    Spacer()

                    if let notebookName = item.notebook?.name {
                        Text(notebookName)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }

                Spacer()

                VStack(spacing: 10) {
                    if showFuriganaOnFront && !item.reading.isEmpty && item.reading != item.headword {
                        Text(item.reading)
                            .font(.title3)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }

                    Text(item.headword)
                        .font(.system(size: item.entryType == .kanji ? 74 : 44, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .multilineTextAlignment(.center)
                }

                Spacer()

                Text("Chạm vào thẻ để lật đáp án")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkTertiary)
            }
            .padding(24)
        }
        .liquidGlassCard(cornerRadius: 24, tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: true)
    }

    private var backFace: some View {
        ZStack {
            SeigaihaPatternView(opacity: 0.035)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

            VStack(spacing: 16) {
                HStack {
                    Text(item.entryType.displayTitle)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassPill()

                    Spacer()

                    Button {
                        speechService.speak(speechText)
                    } label: {
                        Image(systemName: isSpeakingCard ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                            .font(.title3)
                            .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: isSpeakingCard)
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(10)
                            .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.18), interactive: true)
                    }
                    .buttonStyle(.tactile)
                }

                Spacer()

                VStack(spacing: 10) {
                    Text(item.headword)
                        .font(.title.bold())
                        .foregroundStyle(KotoTheme.inkPrimary)

                    if !item.reading.isEmpty && item.reading != item.headword {
                        Text(item.reading)
                            .font(.title3)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }

                    if !item.hanViet.isEmpty {
                        HanVietBadge(item.hanViet, prominent: true, tilted: true)
                    }

                    Divider()
                        .overlay(KotoTheme.editorialSeparator)
                        .padding(.vertical, 4)

                    Text(item.meaningSummary)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .multilineTextAlignment(.center)
                }

                Spacer()

                Text("Lần ôn: \(item.repetitions) • Ease \(String(format: "%.2f", item.easeFactor))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(KotoTheme.inkTertiary)
            }
            .padding(24)
        }
        .liquidGlassCard(cornerRadius: 24, tint: .cyan.opacity(0.14), interactive: true)
    }
}
