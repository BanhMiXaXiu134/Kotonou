import SwiftUI

public struct VocabDetailView: View {
    public let entry: VocabEntry
    public var showsInlineSideContent: Bool = true
    public var onSelectKanji: ((KanjiEntry) -> Void)?
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var viewModel: VocabDetailViewModel
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0
    @State private var addMeaningTrigger = 0
    @State private var isConjugationExpanded = false
    @State private var fallbackGlossTrigger = 0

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
        self._viewModel = State(initialValue: VocabDetailViewModel(entry: entry))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                heroHeaderSection

                Divider().overlay(KotoTheme.editorialSeparator)

                meaningsAndExamplesSection

                if !viewModel.conjugations.isEmpty {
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
                    if !viewModel.constituentKanji.isEmpty {
                        Divider().overlay(KotoTheme.editorialSeparator)
                        kanjiBreakdownSection
                    }
                    if !viewModel.relatedWords.isEmpty {
                        Divider().overlay(KotoTheme.editorialSeparator)
                        relatedWordsSection
                    }
                }
            }
            .id(entry.id)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .animation(Motion.adaptiveGentle(reduceMotion: reduceMotion), value: entry.id)
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 36)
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
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let isPinned = dependencies.studyPinManager.isPinned(kind: .vocab, entryID: String(entry.id))
                Button {
                    HapticService.selection()
                    Task {
                        let outcome = await dependencies.studyPinManager.togglePin(
                            kind: .vocab,
                            entryID: String(entry.id),
                            term: entry.headword,
                            reading: entry.reading,
                            meaningVi: entry.cleanPrimaryGlossVi
                        )
                        switch outcome {
                        case .pinned:
                            dependencies.islandToastManager.show("Đã ghim lên Island", icon: "pin.fill", accent: .success)
                        case .unpinned:
                            dependencies.islandToastManager.show("Đã bỏ ghim", icon: "pin.slash", accent: .neutral)
                        case .unavailable(let reason):
                            dependencies.islandToastManager.show(reason, icon: "info.circle", accent: .warning)
                        }
                    }
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isPinned ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                }
                .accessibilityLabel(isPinned ? "Bỏ ghim Island" : "Ghim lên Dynamic Island")
            }
        }
        #endif
        .task(id: entry.id) {
            viewModel = VocabDetailViewModel(entry: entry)
            await viewModel.load(dependencies: dependencies)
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
                        segments: FuriganaSegmenter.normalizedSegments(
                            entry.furiganaSegments,
                            fallbackSurface: entry.headword,
                            fallbackReading: entry.reading
                        ),
                        fallbackText: entry.headword,
                        baseFont: KotoTheme.minchoFont(size: 42, weight: .bold),
                        rubyFont: .system(size: 17, weight: .medium),
                        rubyColor: KotoTheme.inkSecondary,
                        textColor: KotoTheme.aizomeIndigo,
                        baseFontSize: 42,
                        baseFontWeight: .bold,
                        useMincho: true
                    )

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
                        if !viewModel.combinedHanViet.isEmpty {
                            HanVietBadge(viewModel.combinedHanViet, prominent: false, tilted: true)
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

    // MARK: - Meanings & Examples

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
                        VocabSenseCard(index: idx, sense: sense)
                    }
                }
            }

            if entry.isEnglishFallback {
                englishFallbackGlossSection
            }

            VocabExamplesSection(
                viewModel: viewModel,
                canShowAIButton: viewModel.examples.count < 2 || dependencies.geminiConfigStore.isConfigured,
                onSelectKanji: onSelectKanji,
                onSelectEntry: onSelectEntry,
                onGenerateAI: {
                    HapticService.selection()
                    if !dependencies.networkMonitor.isConnected {
                        dependencies.islandToastManager.show("Cần kết nối mạng để dùng AI", icon: "sparkles", accent: .warning)
                        return
                    }
                    Task { await viewModel.generateAIExamples(dependencies: dependencies) }
                }
            )
        }
    }

    @ViewBuilder
    private var englishFallbackGlossSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let translated = viewModel.translatedFallbackGloss, !translated.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Bản dịch Tiếng Việt")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                        if let src = viewModel.translatedFallbackSource {
                            Text(src.badgeLabel)
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(KotoTheme.editorialSurface, in: Capsule())
                        }
                    }
                    Text(translated)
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
                        Task {
                            let resolved = await viewModel.translateEnglishFallbackGloss(dependencies: dependencies)
                            if !resolved {
                                #if canImport(Translation)
                                if #available(iOS 18.0, macOS 15.0, *) {
                                    fallbackGlossTrigger &+= 1
                                } else {
                                    viewModel.markOfflineFallbackGlossFailed(toastManager: dependencies.islandToastManager)
                                }
                                #else
                                viewModel.markOfflineFallbackGlossFailed(toastManager: dependencies.islandToastManager)
                                #endif
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.isTranslatingGloss {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "translate")
                            }
                            Text(viewModel.isTranslatingGloss ? "Đang dịch..." : "Dịch sang Tiếng Việt")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    .adaptiveGlassButtonStyle()
                    .disabled(viewModel.isTranslatingGloss)

                    Text("Nghĩa tiếng Anh")
                        .font(.caption2)
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
            }

            if let error = viewModel.glossTranslationError {
                Text(error).font(.caption2).foregroundStyle(KotoTheme.hanVietAccent)
            }
        }
        .modifier(VocabGlossOfflineBridge(triggerID: fallbackGlossTrigger, sourceText: entry.cleanMeaningsVi) { result in
            switch result {
            case .success(let translated):
                Task { await viewModel.recordOfflineFallbackGloss(translated, dependencies: dependencies) }
            case .failure:
                viewModel.markOfflineFallbackGlossFailed(toastManager: dependencies.islandToastManager)
            }
        })
    }

    // MARK: - Conjugation, Kanji Breakdown & Related Words

    private var conjugationSection: some View {
        VerbConjugationStudioView(
            entry: entry,
            conjugations: viewModel.conjugations,
            isExpanded: $isConjugationExpanded
        )
    }

    private var kanjiBreakdownSection: some View {
        VocabKanjiBreakdownStrip(kanjiList: viewModel.constituentKanji) { kanji in
            actionFeedbackTrigger += 1
            onSelectKanji?(kanji)
        }
    }

    private var relatedWordsSection: some View {
        VocabRelatedWordsList(words: viewModel.relatedWords) { word in
            actionFeedbackTrigger += 1
            onSelectEntry?(.vocab(word))
        }
    }

    // MARK: - Floating Action Bar

    private var floatingActionBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 4) {
                VocabAudioPillButton(entry: entry).help("Nghe phát âm (⌘P)")
                Divider().frame(height: 18)
                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    ClipboardHelper.copy(entry.headword)
                    dependencies.islandToastManager.show("Đã chép", icon: "doc.on.doc", accent: .success)
                    withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) { didCopy = true }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) { didCopy = false }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                        Text(didCopy ? "Đã chép" : "Chép").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(didCopy ? KotoTheme.jlptColor(for: 5) : KotoTheme.inkPrimary)
                    .padding(.horizontal, 12).padding(.vertical, 8).contentShape(Capsule())
                }
                .buttonStyle(.tactile)
                Divider().frame(height: 18)
                BookmarkButton(
                    payload: BookmarkPayload(
                        entryType: .vocab,
                        entryID: entry.id,
                        headword: entry.headword,
                        reading: entry.reading,
                        hanViet: viewModel.combinedHanViet,
                        meaningSummary: entry.cleanPrimaryGlossVi
                    ),
                    compactStyle: true
                )
                Divider().frame(height: 18)
                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    addMeaningTrigger += 1
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill").font(.subheadline.weight(.semibold))
                        Text("Nghĩa").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Capsule())
                }
                .buttonStyle(.tactile)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .liquidGlassPill(interactive: true)
            .shadow(color: .black.opacity(0.10), radius: 12, x: 0, y: 4)
        }
        .padding(.bottom, 8)
    }
}
