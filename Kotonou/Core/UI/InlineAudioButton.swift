import SwiftUI

/// Isolated audio playback trigger that owns `@Environment(SpeechService.self)` locally
/// so toggling playback state only invalidates this leaf button instead of redrawing parent lists or detail views.
public struct InlineAudioButton: View {
    public enum Target: Sendable {
        case vocab(VocabEntry)
        case kanji(KanjiEntry)
        case sentence(String)
        case word(String)
    }

    public enum Style: Sendable {
        case compact
        case pill(title: String)
    }

    public let target: Target
    public var style: Style = .compact

    @Environment(SpeechService.self) private var speechService

    public init(target: Target, style: Style = .compact) {
        self.target = target
        self.style = style
    }

    private var isPlaying: Bool {
        switch target {
        case .vocab(let entry):
            return speechService.isSpeaking(entry.headword) || speechService.isSpeaking(entry.reading)
        case .kanji(let entry):
            let primary = entry.onyomi.first ?? entry.kunyomi.first ?? entry.literal
            return speechService.isSpeaking(primary) || speechService.isSpeaking(entry.literal)
        case .sentence(let text), .word(let text):
            return speechService.isSpeaking(text)
        }
    }

    public var body: some View {
        Button {
            HapticService.selection()
            triggerPlayback()
        } label: {
            switch style {
            case .compact:
                Image(systemName: isPlaying ? "speaker.wave.3.fill" : "speaker.wave.2")
                    .font(.caption.weight(.semibold))
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: isPlaying)
                    .foregroundStyle(isPlaying ? Color.white : KotoTheme.aizomeIndigo)
                    .frame(width: 30, height: 30)
                    .background(isPlaying ? KotoTheme.aizomeIndigo : KotoTheme.aizomeSoftSurface, in: Circle())
            case .pill(let title):
                Label(
                    title,
                    systemImage: isPlaying ? "speaker.wave.3.fill" : "speaker.wave.2.fill"
                )
                .font(.subheadline.weight(.semibold))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: isPlaying)
            }
        }
        .buttonStyle(.tactile)
        .accessibilityLabel("Nghe phát âm")
    }

    private func triggerPlayback() {
        switch target {
        case .vocab(let entry):
            speechService.speakVocab(entry)
        case .kanji(let entry):
            speechService.speakKanji(entry)
        case .sentence(let text):
            speechService.speakSentence(text)
        case .word(let text):
            speechService.speak(text)
        }
    }
}
