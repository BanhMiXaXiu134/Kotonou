import SwiftUI

public struct GrammarDetailView: View {
    public let entry: GrammarEntry
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var examples: [ExampleSentence] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0

    public init(entry: GrammarEntry, onSelectEntry: ((DictionarySelection) -> Void)? = nil) {
        self.entry = entry
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerSection

                Divider().overlay(KotoTheme.editorialSeparator)

                explanationSection

                Divider().overlay(KotoTheme.editorialSeparator)

                examplesSection
            }
            .id(entry.id)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .animation(reduceMotion ? nil : Motion.gentle, value: entry.id)
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .adaptiveSoftScrollEdgeEffect()
        .background(LiquidGlassBackdrop())
        .safeAreaInset(edge: .bottom) {
            floatingActionBar
        }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: actionFeedbackTrigger)
        #endif
        .navigationTitle(entry.pattern)
        .task(id: entry.id) {
            await loadExamples()
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(entry.pattern)
                    .font(.title.bold())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                if let jlpt = entry.jlptLabel {
                    JLPTBadge(label: jlpt)
                }
                Spacer()
            }

            Text(VocabEntry.stripEnglishMarker(entry.shortMeaningVi))
                .font(.headline.weight(.medium))
                .foregroundStyle(KotoTheme.inkPrimary)

            if !entry.formation.isEmpty {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(KotoTheme.aizomeIndigo)
                        .frame(width: 3.5)
                        .clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cấu trúc")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KotoTheme.inkSecondary)
                        Text(entry.formation)
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var explanationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Giải thích chi tiết", systemImage: "text.alignleft")
            Text(VocabEntry.stripEnglishMarker(entry.explanationVi))
                .font(.body)
                .foregroundStyle(KotoTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if !entry.notesVi.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.jlptColor(for: 3))
                        .padding(.top, 2)
                    Text(entry.notesVi)
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.editorialSubtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var examplesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader("Ví dụ minh hoạ", systemImage: "quote.bubble", trailingText: "\(examples.count)")

            if examples.isEmpty {
                Text("Chưa có ví dụ liên kết.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            } else {
                VStack(spacing: 12) {
                    ForEach(examples) { ex in
                        HStack(alignment: .top, spacing: 10) {
                            Rectangle()
                                .fill(KotoTheme.aizomeIndigo.opacity(0.45))
                                .frame(width: 2.5)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 4) {
                                Text(highlightedSentence(ex.jpText))
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                                InteractiveJapaneseText(text: ex.jpText, font: .caption) { selection in
                                    onSelectEntry?(selection)
                                }
                                .opacity(0.75)
                                Text(ex.viText)
                                    .font(.subheadline)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                            Spacer(minLength: 4)
                            Button {
                                actionFeedbackTrigger += 1
                                HapticService.selection()
                                speechService.speakSentence(ex.jpText)
                            } label: {
                                let playing = speechService.isSpeaking(ex.jpText)
                                Image(systemName: playing ? "speaker.wave.3.fill" : "speaker.wave.2")
                                    .font(.caption.weight(.semibold))
                                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: playing)
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                    .frame(width: 30, height: 30)
                                    .background(KotoTheme.aizomeSoftSurface, in: Circle())
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                }
            }
        }
    }

    private var floatingActionBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    ClipboardHelper.copy(entry.pattern)
                    withAnimation(reduceMotion ? nil : Motion.snappy) {
                        didCopy = true
                    }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            didCopy = false
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                        Text(didCopy ? "Đã chép" : "Chép mẫu")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(didCopy ? KotoTheme.jlptColor(for: 5) : KotoTheme.inkPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Capsule())
                }
                .buttonStyle(.tactile)

                Divider()
                    .frame(height: 18)

                BookmarkButton(
                    payload: BookmarkPayload(
                        entryType: .grammar,
                        entryID: entry.id,
                        headword: entry.pattern,
                        reading: entry.patternKana,
                        meaningSummary: entry.shortMeaningVi
                    ),
                    compactStyle: true
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .liquidGlassPill(interactive: true)
        }
        .padding(.bottom, 8)
    }

    private func highlightedSentence(_ sentence: String) -> AttributedString {
        var attr = AttributedString(sentence)
        let needle = entry.patternKana.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let range = attr.range(of: needle) else {
            return attr
        }
        attr[range].foregroundColor = KotoTheme.aizomeIndigo
        attr[range].underlineStyle = .single
        return attr
    }

    private func loadExamples() async {
        guard let db = dependencies.database else { return }
        do {
            examples = try await db.fetchExamples(forGrammarID: entry.id, limit: 15)
        } catch {
            examples = []
        }
    }
}
