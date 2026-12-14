import SwiftUI
#if canImport(Translation)
import Translation
#endif

public struct GrammarDetailView: View {
    public let entry: GrammarEntry
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var examples: [ExampleSentence] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0
    @State private var grammarTranslator = GrammarTranslationService.shared
    @State private var isTranslatingGrammar = false
    @State private var showVietnameseTranslation = false
    @State private var translationError: String?

    #if canImport(Translation)
    @State private var nativeTranslateTrigger = 0
    @State private var isNativePackInstalled = false
    #endif

    public init(entry: GrammarEntry, onSelectEntry: ((DictionarySelection) -> Void)? = nil) {
        self.entry = entry
        self.onSelectEntry = onSelectEntry
    }

    private var cachedTranslation: CachedGrammarTranslation? {
        _ = grammarTranslator.cacheRevision
        return grammarTranslator.cachedTranslation(for: entry.id)
    }

    private var hasEnglishContent: Bool {
        GrammarTranslationService.entryHasEnglishContent(entry, examples: examples)
    }

    private var displayedShortMeaning: String {
        if showVietnameseTranslation, let cached = cachedTranslation, !cached.shortMeaningVi.isEmpty {
            return cached.shortMeaningVi
        }
        return VocabEntry.stripEnglishMarker(entry.shortMeaningVi)
    }

    private var displayedExplanation: String {
        if showVietnameseTranslation, let cached = cachedTranslation, !cached.explanationVi.isEmpty {
            return cached.explanationVi
        }
        return VocabEntry.stripEnglishMarker(entry.explanationVi)
    }

    private var displayedNotes: String {
        if showVietnameseTranslation, let cached = cachedTranslation, !cached.notesVi.isEmpty {
            return cached.notesVi
        }
        return VocabEntry.stripEnglishMarker(entry.notesVi)
    }

    private func displayedExampleGloss(_ ex: ExampleSentence) -> String {
        if showVietnameseTranslation,
           let cached = cachedTranslation,
           let translatedEx = cached.exampleViByID[ex.id],
           !translatedEx.isEmpty {
            return translatedEx
        }
        return VocabEntry.stripEnglishMarker(ex.viText)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                Divider().overlay(KotoTheme.editorialSeparator)

                explanationSection

                Divider().overlay(KotoTheme.editorialSeparator)

                examplesSection
            }
            .id(entry.id)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .animation(reduceMotion ? nil : Motion.gentle, value: entry.id)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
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
        .navigationTitle(entry.pattern)
        .task(id: entry.id) {
            dependencies.searchHistoryStore.recordSelection(.grammar(entry))
            translationError = nil
            isTranslatingGrammar = false
            await loadExamples()
            if grammarTranslator.cachedTranslation(for: entry.id) != nil {
                showVietnameseTranslation = true
            } else {
                showVietnameseTranslation = false
            }
            await checkNativeTranslationAvailability()
        }
        .modifier(GrammarNativeTranslationBridge(
            entry: entry,
            examples: examples,
            triggerID: nativeTranslateTrigger,
            onSuccess: { cached in
                grammarTranslator.storeTranslation(cached, for: entry.id)
                isTranslatingGrammar = false
                translationError = nil
                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                    showVietnameseTranslation = true
                }
            },
            onFailure: {
                Task {
                    await runHTTPGrammarTranslation()
                }
            }
        ))
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(entry.pattern)
                    .font(KotoTheme.minchoFont(size: 30, weight: .bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                if let jlpt = entry.jlptLabel {
                    JLPTBadge(label: jlpt)
                }
                Spacer()
            }

            Text(displayedShortMeaning)
                .font(.headline.weight(.semibold))
                .foregroundStyle(KotoTheme.inkPrimary)

            if !entry.formation.isEmpty {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(KotoTheme.aizomeIndigo)
                        .frame(width: 4)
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
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nintendoCard(cornerRadius: 14)
            }
        }
    }

    private var explanationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DetailSectionHeader("Giải thích chi tiết", systemImage: "text.alignleft")

                if hasEnglishContent || cachedTranslation != nil {
                    Button {
                        actionFeedbackTrigger += 1
                        HapticService.selection()
                        handleTranslateToggleTapped()
                    } label: {
                        HStack(spacing: 5) {
                            if isTranslatingGrammar {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: showVietnameseTranslation ? "globe" : "character.bubble.fill")
                                    .font(.caption2.weight(.bold))
                            }
                            Text(
                                isTranslatingGrammar
                                    ? "Đang dịch..."
                                    : (showVietnameseTranslation ? "Xem bản gốc (EN)" : "Dịch sang Tiếng Việt")
                            )
                            .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.nintendoKeycap(
                        color: showVietnameseTranslation ? KotoTheme.editorialSubtleSurface : KotoTheme.aizomeIndigo,
                        foreground: showVietnameseTranslation ? KotoTheme.inkPrimary : .white,
                        cornerRadius: 10
                    ))
                    .disabled(isTranslatingGrammar)
                }
            }

            Text(displayedExplanation)
                .font(.body)
                .foregroundStyle(KotoTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nintendoCard(cornerRadius: 16)

            if let translationError {
                Text(translationError)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }

            if !displayedNotes.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.jlptColor(for: 3))
                        .padding(.top, 2)
                    Text(displayedNotes)
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.editorialSubtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                VStack(spacing: 10) {
                    ForEach(examples) { ex in
                        HStack(alignment: .top, spacing: 10) {
                            Rectangle()
                                .fill(KotoTheme.aizomeIndigo)
                                .frame(width: 3)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 4) {
                                Text(highlightedSentence(ex.jpText))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                                InteractiveJapaneseText(text: ex.jpText, font: .caption) { selection in
                                    onSelectEntry?(selection)
                                }
                                Text(displayedExampleGloss(ex))
                                    .font(.subheadline)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                            Spacer(minLength: 4)
                            InlineAudioButton(target: .sentence(ex.jpText))
                        }
                        .padding(12)
                        .nintendoCard(cornerRadius: 14)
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
                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                        didCopy = true
                    }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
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
                        meaningSummary: displayedShortMeaning
                    ),
                    compactStyle: true
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .liquidGlassPill(interactive: true)
            .shadow(color: .black.opacity(0.10), radius: 12, x: 0, y: 4)
        }
        .padding(.bottom, 8)
    }

    // MARK: - EN -> VI Grammar Translation Flow

    private func handleTranslateToggleTapped() {
        if cachedTranslation != nil {
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                showVietnameseTranslation.toggle()
            }
            return
        }

        translationError = nil
        isTranslatingGrammar = true

        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *), isNativePackInstalled {
            nativeTranslateTrigger &+= 1
            return
        }
        #endif

        Task {
            await runHTTPGrammarTranslation()
        }
    }

    private func checkNativeTranslationAvailability() async {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            let availability = LanguageAvailability()
            let status = await availability.status(
                from: Locale.Language(identifier: "en"),
                to: Locale.Language(identifier: "vi")
            )
            isNativePackInstalled = (status == .installed)
            return
        }
        #endif
        isNativePackInstalled = false
    }

    private func runHTTPGrammarTranslation() async {
        do {
            _ = try await TranslationCoordinator.shared.translateGrammarBatchedHTTP(
                entry: entry,
                examples: examples
            )
            isTranslatingGrammar = false
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                showVietnameseTranslation = true
            }
        } catch {
            isTranslatingGrammar = false
            translationError = "Không thể dịch ngữ pháp khi ngoại tuyến hoàn toàn hoặc mất kết nối mạng."
        }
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

// MARK: - Swift 6 Safe On-Device EN -> VI Grammar Translation Bridge

private struct GrammarNativeTranslationBridge: ViewModifier {
    let entry: GrammarEntry
    let examples: [ExampleSentence]
    let triggerID: Int
    let onSuccess: @MainActor (CachedGrammarTranslation) -> Void
    let onFailure: @MainActor () -> Void

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            content.modifier(GrammarNativeTranslationAvailableModifier(
                entry: entry,
                examples: examples,
                triggerID: triggerID,
                onSuccess: onSuccess,
                onFailure: onFailure
            ))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, macOS 15.0, *)
private struct GrammarNativeTranslationAvailableModifier: ViewModifier {
    let entry: GrammarEntry
    let examples: [ExampleSentence]
    let triggerID: Int
    let onSuccess: @MainActor (CachedGrammarTranslation) -> Void
    let onFailure: @MainActor () -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: triggerID) { _, newVal in
                guard newVal > 0 else { return }
                let src = Locale.Language(identifier: "en")
                let dst = Locale.Language(identifier: "vi")
                if var existing = configuration, existing.source == src, existing.target == dst {
                    existing.invalidate()
                    configuration = existing
                } else {
                    configuration = TranslationSession.Configuration(source: src, target: dst)
                }
            }
            .modifier(GrammarNonisolatedTranslationWrapper(
                configuration: configuration,
                entry: entry,
                examples: examples,
                onSuccess: onSuccess,
                onFailure: onFailure
            ))
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct GrammarNonisolatedTranslationWrapper: ViewModifier {
    let configuration: TranslationSession.Configuration?
    let entry: GrammarEntry
    let examples: [ExampleSentence]
    let onSuccess: @MainActor (CachedGrammarTranslation) -> Void
    let onFailure: @MainActor () -> Void

    nonisolated func body(content: Content) -> some View {
        let grammarEntry = entry
        let exList = examples
        let successCB = onSuccess
        let failureCB = onFailure

        content.translationTask(configuration) { session in
            do {
                let cached = try await TranslationCoordinator.translateGrammarBatchedOnDevice(
                    entry: grammarEntry,
                    examples: exList,
                    using: session
                )
                await successCB(cached)
            } catch {
                await failureCB()
            }
        }
    }
}
#endif
