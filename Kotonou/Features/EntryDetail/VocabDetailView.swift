import SwiftUI
#if canImport(Translation)
import Translation
#endif

public struct VocabDetailView: View {
    public let entry: VocabEntry
    public var showsInlineSideContent: Bool = true
    public var onSelectKanji: ((KanjiEntry) -> Void)?
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var examples: [ExampleSentence] = []
    @State private var constituentKanji: [KanjiEntry] = []
    @State private var relatedWords: [VocabEntry] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0
    @State private var addMeaningTrigger = 0
    @State private var isConjugationExpanded = false

    public init(
        entry: VocabEntry,
        showsInlineSideContent: Bool = true,
        onSelectKanji: ((KanjiEntry) -> Void)? = nil,
        onSelectEntry: ((DictionarySelection) -> Void)? = nil
    ) {
        self.entry = entry
        self.showsInlineSideContent = showsInlineSideContent
        self.onSelectKanji = onSelectKanji
        self.onSelectEntry = onSelectEntry
    }

    private var combinedHanViet: String {
        if !entry.hanViet.isEmpty {
            return entry.hanViet
        }
        return constituentKanji
            .map { $0.hanViet.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private var conjugations: [ConjugationForm] {
        ConjugationEngine.conjugate(entry: entry)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                heroHeaderSection

                Divider().overlay(KotoTheme.editorialSeparator)

                meaningsAndExamplesSection

                if !conjugations.isEmpty {
                    Divider().overlay(KotoTheme.editorialSeparator)
                    conjugationSection
                }

                Divider().overlay(KotoTheme.editorialSeparator)

                CommunityMeaningsSection(
                    entryKey: "vocab:\(entry.id)",
                    headword: entry.headword,
                    externalAddTrigger: addMeaningTrigger
                )

                if showsInlineSideContent {
                    if !constituentKanji.isEmpty {
                        Divider().overlay(KotoTheme.editorialSeparator)
                        kanjiBreakdownSection
                    }
                    if !relatedWords.isEmpty {
                        Divider().overlay(KotoTheme.editorialSeparator)
                        relatedWordsSection
                    }
                }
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
        .background(AmbientCanvasView())
        .safeAreaInset(edge: .bottom) {
            floatingActionBar
        }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: actionFeedbackTrigger)
        #endif
        .navigationTitle(entry.headword)
        .task(id: entry.id) {
            dependencies.searchHistoryStore.recordSelection(.vocab(entry))
            await loadRelatedData()
        }
    }

    // MARK: - Editorial Header

    private var heroHeaderSection: some View {
        ZStack(alignment: .topTrailing) {
            if let watermarkChar = entry.headword.first.map(String.init), !watermarkChar.isEmpty {
                Text(watermarkChar)
                    .font(KotoTheme.minchoFont(size: 160, weight: .bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.045))
                    .offset(x: 12, y: -22)
                    .allowsHitTesting(false)
            }

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    FuriganaText(
                        segments: entry.furiganaSegments,
                        fallbackText: entry.headword,
                        baseFont: KotoTheme.minchoFont(size: 44, weight: .bold),
                        rubyFont: .caption.weight(.medium)
                    )
                    .foregroundStyle(KotoTheme.aizomeIndigo)

                    HStack(spacing: 8) {
                        if entry.headword != entry.reading && !entry.reading.isEmpty {
                            Text(entry.reading)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        if !entry.romaji.isEmpty {
                            Text(entry.romaji)
                                .font(.caption)
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                    }

                    FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        if !combinedHanViet.isEmpty {
                            HanVietBadge(combinedHanViet, prominent: false, tilted: true)
                        }
                        if let jlpt = entry.jlptLabel {
                            JLPTBadge(label: jlpt)
                        }
                        if entry.isCommon {
                            Text("Thông dụng")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(KotoTheme.jlptColor(for: 5).opacity(0.12), in: Capsule())
                                .foregroundStyle(KotoTheme.jlptColor(for: 5))
                        }
                        ForEach(POSTagTranslator.translatedUnique(entry.posTags), id: \.self) { tag in
                            POSTagChip(tag)
                        }
                    }

                    if !entry.altForms.isEmpty {
                        Text("Cách viết khác: \(entry.altForms.prefix(3).joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("語\n彙")
                    .font(KotoTheme.minchoFont(size: 10, weight: .bold))
                    .lineSpacing(2)
                    .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.45))
                    .padding(.vertical, 5)
                    .padding(.horizontal, 4)
                    .background(KotoTheme.aizomeSoftSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    // MARK: - Meanings & Bilingual Examples

    private var meaningsAndExamplesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            DetailSectionHeader("Nghĩa tiếng Việt", systemImage: "text.book.closed")

            if entry.senses.isEmpty {
                Text(entry.cleanMeaningsVi)
                    .font(.body)
                    .foregroundStyle(KotoTheme.inkPrimary)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(entry.senses.enumerated()), id: \.offset) { idx, sense in
                        let translatedPOS = POSTagTranslator.translatedUnique(sense.pos)
                        let cleanGlosses = sense.glossVi
                            .flatMap { raw -> [String] in
                                let stripped = VocabEntry.stripEnglishMarker(raw)
                                return stripped.split(separator: ";").map {
                                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .filter { !$0.isEmpty }

                        VStack(alignment: .leading, spacing: 8) {
                            if !translatedPOS.isEmpty {
                                FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                                    ForEach(translatedPOS, id: \.self) { pos in
                                        POSTagChip(pos)
                                    }
                                }
                            }

                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(idx + 1).")
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(KotoTheme.aizomeIndigo)

                                if cleanGlosses.count <= 1 {
                                    Text(cleanGlosses.first ?? "")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                        .lineSpacing(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(Array(cleanGlosses.enumerated()), id: \.offset) { gIdx, gloss in
                                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                                Text("•")
                                                    .font(.caption.bold())
                                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                                Text(gloss)
                                                    .font(.body.weight(gIdx == 0 ? .medium : .regular))
                                                    .foregroundStyle(KotoTheme.inkPrimary)
                                                    .lineSpacing(3)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                    }
                                }
                            }

                            if let notes = sense.notes, !notes.isEmpty {
                                Text(notes)
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .padding(.leading, 20)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .nintendoCard(cornerRadius: 14)
                    }
                }
            }

            if entry.isEnglishFallback {
                #if canImport(Translation)
                if #available(iOS 18.0, macOS 15.0, *) {
                    EnglishGlossTranslatorView(
                        entryID: entry.id,
                        englishText: entry.cleanMeaningsVi
                    )
                } else {
                    Text("Mục từ này hiện chỉ có giải nghĩa tiếng Anh gốc.")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
                #endif
            }

            if !examples.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    DetailSectionHeader("Ví dụ minh hoạ", systemImage: "quote.bubble", trailingText: "\(examples.count)")
                        .padding(.top, 4)

                    ForEach(examples.prefix(8)) { ex in
                        HStack(alignment: .top, spacing: 10) {
                            Rectangle()
                                .fill(KotoTheme.aizomeIndigo.opacity(0.45))
                                .frame(width: 2.5)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 5) {
                                InteractiveJapaneseText(
                                    text: ex.jpText,
                                    font: .subheadline.weight(.medium),
                                    showsFuriganaToggle: true
                                ) { selection in
                                    if let onSelectEntry {
                                        onSelectEntry(selection)
                                    } else if case .kanji(let kanji) = selection {
                                        onSelectKanji?(kanji)
                                    }
                                }
                                Text(ex.viText)
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }

                            Spacer(minLength: 4)

                            InlineAudioButton(target: .sentence(ex.jpText))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Collapsible Offline 12-Form Conjugation Table

    private var conjugationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                HapticService.selection()
                withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                    isConjugationExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "tablecells.badge.ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    Text("Bảng chia thể")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                    Text("\(conjugations.count) dạng")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    Spacer()
                    Image(systemName: isConjugationExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
                .padding(12)
                .nintendoCard(cornerRadius: 14)
            }
            .buttonStyle(.plain)

            if isConjugationExpanded {
                VStack(spacing: 0) {
                    ForEach(Array(conjugations.enumerated()), id: \.element.id) { idx, form in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(form.labelVi)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                Text(form.formNameJp)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(KotoTheme.inkTertiary)
                            }
                            .frame(width: 118, alignment: .leading)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(form.surface)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                                if form.reading != form.surface {
                                    Text(form.reading)
                                        .font(.caption2)
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            InlineAudioButton(target: .word(form.reading))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)

                        if idx < conjugations.count - 1 {
                            Divider().overlay(KotoTheme.editorialSeparator)
                        }
                    }
                }
                .nintendoCard(cornerRadius: 16)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: - Inline Kanji Breakdown Strip

    private var kanjiBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Hán tự thành phần", systemImage: "character.ja", trailingText: "\(constituentKanji.count) chữ")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(constituentKanji) { kanji in
                        Button {
                            actionFeedbackTrigger += 1
                            HapticService.selection()
                            onSelectKanji?(kanji)
                        } label: {
                            VStack(spacing: 4) {
                                Text(kanji.literal)
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                if !kanji.hanViet.isEmpty {
                                    Text(kanji.hanViet)
                                        .font(.caption2.bold())
                                        .tracking(0.6)
                                        .foregroundStyle(KotoTheme.hanVietAccent)
                                        .lineLimit(1)
                                }
                                Text(VocabEntry.stripEnglishMarker(kanji.meaningVi.split(separator: ";").first.map(String.init) ?? ""))
                                    .font(.system(size: 10))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 82)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 6)
                            .nintendoCard(cornerRadius: 14)
                        }
                        .buttonStyle(.tactile)
                    }
                }
            }
        }
    }

    // MARK: - Inline Related Words

    private var relatedWordsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader("Từ liên quan", systemImage: "link", trailingText: "\(relatedWords.count)")

            VStack(spacing: 0) {
                ForEach(Array(relatedWords.enumerated()), id: \.element.id) { idx, word in
                    Button {
                        actionFeedbackTrigger += 1
                        HapticService.selection()
                        onSelectEntry?(.vocab(word))
                    } label: {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(word.headword)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                    if word.headword != word.reading {
                                        Text(word.reading)
                                            .font(.caption)
                                            .foregroundStyle(KotoTheme.inkSecondary)
                                    }
                                    if !word.hanViet.isEmpty {
                                        HanVietBadge(word.hanViet)
                                    }
                                }
                                Text(word.cleanPrimaryGlossVi)
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let jlpt = word.jlptLabel {
                                JLPTBadge(label: jlpt)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < relatedWords.count - 1 {
                        Divider().overlay(KotoTheme.editorialSeparator)
                    }
                }
            }
        }
    }

    // MARK: - Pure Floating Liquid Glass Action Pill Bar

    private var floatingActionBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 4) {
                VocabAudioPillButton(entry: entry)
                    .help("Nghe phát âm (⌘P)")

                Divider()
                    .frame(height: 18)

                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    ClipboardHelper.copy(entry.headword)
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
                        Text(didCopy ? "Đã chép" : "Chép")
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
                        entryType: .vocab,
                        entryID: entry.id,
                        headword: entry.headword,
                        reading: entry.reading,
                        hanViet: combinedHanViet,
                        meaningSummary: entry.cleanPrimaryGlossVi
                    ),
                    compactStyle: true
                )

                Divider()
                    .frame(height: 18)

                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    addMeaningTrigger += 1
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("Nghĩa")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Capsule())
                }
                .buttonStyle(.tactile)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .liquidGlassPill(interactive: true)
            .shadow(color: .black.opacity(0.10), radius: 12, x: 0, y: 4)
        }
        .padding(.bottom, 8)
    }

    private func loadRelatedData() async {
        guard let db = dependencies.database else { return }
        do {
            async let fetchedExamples = db.fetchExamples(forVocabID: entry.id, limit: 12)
            async let fetchedKanji = db.fetchKanji(inWord: entry.headword)
            async let fetchedRelated = db.fetchRelatedVocab(for: entry, limit: 8)
            examples = try await fetchedExamples
            constituentKanji = try await fetchedKanji
            relatedWords = try await fetchedRelated
        } catch {
            examples = []
            constituentKanji = []
            relatedWords = []
        }
    }
}

/// Leaf audio button isolating `SpeechService` observation so `VocabDetailView` stays 120Hz.
private struct VocabAudioPillButton: View {
    let entry: VocabEntry
    @Environment(SpeechService.self) private var speechService

    private var isSpeakingCurrent: Bool {
        speechService.isSpeaking(entry.headword) || speechService.isSpeaking(entry.reading)
    }

    var body: some View {
        Button {
            HapticService.impact(.light)
            speechService.speakVocab(entry)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isSpeakingCurrent ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                    .font(.subheadline.weight(.semibold))
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: isSpeakingCurrent)
                Text(isSpeakingCurrent ? "Đang đọc" : "Phát âm")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isSpeakingCurrent ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Capsule())
        }
        .buttonStyle(.tactile)
    }
}

#if canImport(Translation)
@available(iOS 18.0, macOS 15.0, *)
private struct EnglishGlossTranslatorView: View {
    let entryID: Int64
    let englishText: String

    @State private var translatedText: String?
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var isTranslating = false
    @State private var errorMessage: String?

    private var cacheKey: String {
        "kotonou.vi_translation.\(entryID)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let translatedText, !translatedText.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bản dịch Tiếng Việt (trên thiết bị)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    Text(translatedText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    Button {
                        errorMessage = nil
                        isTranslating = true
                        if translationConfig == nil {
                            translationConfig = TranslationSession.Configuration(
                                source: Locale.Language(identifier: "en"),
                                target: Locale.Language(identifier: "vi")
                            )
                        } else {
                            translationConfig?.invalidate()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isTranslating {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "translate")
                            }
                            Text(isTranslating ? "Đang dịch..." : "Dịch sang Tiếng Việt")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .adaptiveGlassButtonStyle()
                    .disabled(isTranslating)

                    Text("Nghĩa tiếng Anh")
                        .font(.caption2)
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }
        }
        .onAppear {
            if let cached = UserDefaults.standard.string(forKey: cacheKey), !cached.isEmpty {
                translatedText = cached
            }
        }
        .modifier(TranslationExecutorModifier(
            configuration: translationConfig,
            sourceText: englishText,
            onResult: { result in
                switch result {
                case .success(let raw):
                    let output = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !output.isEmpty {
                        translatedText = output
                        UserDefaults.standard.set(output, forKey: cacheKey)
                    }
                    isTranslating = false
                case .failure:
                    isTranslating = false
                    errorMessage = "Cần tải gói dịch Tiếng Anh – Tiếng Việt trong Cài đặt Apple Translate."
                }
            }
        ))
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct TranslationExecutorModifier: ViewModifier {
    let configuration: TranslationSession.Configuration?
    let sourceText: String
    let onResult: @MainActor (Result<String, Error>) -> Void

    nonisolated func body(content: Content) -> some View {
        let text = sourceText
        let callback = onResult
        content.translationTask(configuration) { session in
            do {
                let response = try await session.translate(text)
                await callback(.success(response.targetText))
            } catch {
                await callback(.failure(error))
            }
        }
    }
}
#endif
