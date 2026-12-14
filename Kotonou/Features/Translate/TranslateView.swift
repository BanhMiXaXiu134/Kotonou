import SwiftData
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Japanese <-> Vietnamese Sentence Translator & Parallel Hybrid Word Analyzer.
public struct TranslateView: View {
    public var initialText: String
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \TranslationHistoryItem.createdAt, order: .reverse) private var historyItems: [TranslationHistoryItem]

    @State private var vm: TranslateViewModel
    @State private var isShowingVoice = false
    @State private var isShowingOCR = false
    @State private var isConfirmingClearHistory = false
    @FocusState private var isInputFocused: Bool

    public init(
        initialText: String = "",
        onSelectEntry: ((DictionarySelection) -> Void)? = nil
    ) {
        self.initialText = initialText
        self.onSelectEntry = onSelectEntry
        self._vm = State(initialValue: TranslateViewModel(initialText: initialText))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                directionHeaderBar

                sourceInputCard

                if vm.isTranslating || !vm.translatedText.isEmpty || vm.errorMessage != nil {
                    translatedOutputCard
                }

                if !vm.analyzedTokens.isEmpty {
                    interactiveBreakdownSection
                }

                if !historyItems.isEmpty {
                    TranslationHistorySection(
                        historyItems: historyItems,
                        onSelectItem: { item in
                            HapticService.selection()
                            isInputFocused = false
                            vm.loadHistoryItem(item, tokenizer: dependencies.sentenceTokenizerService)
                        },
                        onDeleteItem: deleteHistoryItem,
                        onRequestClearAll: { isConfirmingClearHistory = true }
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .adaptiveSoftScrollEdgeEffect()
        .background(AmbientCanvasView())
        .contentShape(Rectangle())
        .onTapGesture {
            isInputFocused = false
        }
        .confirmationDialog(
            "Xoá toàn bộ lịch sử dịch?",
            isPresented: $isConfirmingClearHistory,
            titleVisibility: .visible
        ) {
            Button("Xoá tất cả", role: .destructive) {
                clearAllHistory()
            }
            Button("Huỷ", role: .cancel) {}
        }
        .navigationTitle("Dịch câu")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button("Xoá") {
                    vm.clearAllInputAndOutput()
                }
                .disabled(vm.inputText.isEmpty)

                Spacer()

                Button("Xong") {
                    isInputFocused = false
                }
                .fontWeight(.semibold)
            }
        }
        #endif
        .task(id: vm.direction) {
            vm.refreshNativeAvailability()
        }
        .onChange(of: initialText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                vm.direction = .jaToVi
                isInputFocused = false
                vm.performExplicitTranslate(
                    sourceOverride: trimmed,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        }
        .task {
            let trimmed = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && vm.translatedText.isEmpty {
                vm.performExplicitTranslate(
                    sourceOverride: trimmed,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        }
        .sheet(isPresented: $isShowingVoice) {
            VoiceInputSheetView { spoken in
                let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                vm.performExplicitTranslate(
                    sourceOverride: trimmed,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isShowingOCR) {
            ocrScannerSheet
        }
        #else
        .sheet(isPresented: $isShowingOCR) {
            ocrScannerSheet
        }
        #endif
        .sheet(item: $vm.selectedToken) { token in
            TokenBreakdownDetailSheet(
                token: token,
                fallbackKanji: vm.fallbackKanjiForSelectedToken,
                onOpenFullEntry: { selection in
                    vm.selectedToken = nil
                    onSelectEntry?(selection)
                }
            )
            #if os(iOS)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            #endif
        }
        .modifier(NativeTranslationBridgeModifier(
            sourceCode: vm.direction.sourceCode,
            targetCode: vm.direction.targetCode,
            triggerID: nativeConfigTrigger,
            sourceText: nativeSourceText,
            onCompleted: { completedSource, result in
                vm.handleNativeTranslationCompletion(
                    completedSource: completedSource,
                    result: result,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        ))
    }

    private var nativeConfigTrigger: Int {
        #if canImport(Translation)
        return vm.nativeConfigVersion
        #else
        return 0
        #endif
    }

    private var nativeSourceText: String {
        #if canImport(Translation)
        return vm.pendingNativeSource
        #else
        return ""
        #endif
    }

    private var ocrScannerSheet: some View {
        OCRScannerView(
            onSelectWord: { word in
                Task {
                    if let entry = try? await dependencies.database?.searchVocab(query: word, limit: 1).first {
                        onSelectEntry?(.vocab(entry))
                    }
                }
            },
            onTranslateText: { text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                vm.direction = .jaToVi
                vm.performExplicitTranslate(
                    sourceOverride: trimmed,
                    dependencies: dependencies,
                    historyItems: historyItems,
                    modelContext: modelContext
                )
            }
        )
    }

    // MARK: - Direction Bar

    private var directionHeaderBar: some View {
        HStack(spacing: 10) {
            Text(vm.direction.sourceLabel)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .nintendoCard(cornerRadius: 14)

            Button {
                HapticService.selection()
                isInputFocused = false
                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                    vm.swapLanguages(
                        dependencies: dependencies,
                        historyItems: historyItems,
                        modelContext: modelContext
                    )
                }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .frame(width: 42, height: 38)
            }
            .buttonStyle(.nintendoKeycap(
                color: KotoTheme.editorialSurface,
                foreground: KotoTheme.aizomeIndigo,
                cornerRadius: 12
            ))
            .accessibilityLabel("Đổi chiều dịch")

            Text(vm.direction.targetLabel)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.inkPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .nintendoCard(cornerRadius: 14)
        }
    }

    // MARK: - Source Input Card

    private var sourceInputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if vm.inputText.isEmpty {
                    Text(vm.direction == .jaToVi
                         ? "Nhập hoặc dán câu tiếng Nhật cần dịch & phân tích..."
                         : "Nhập câu tiếng Việt để dịch sang tiếng Nhật...")
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkTertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $vm.inputText)
                    .font(.body)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($isInputFocused)
                    .frame(minHeight: 104, maxHeight: 165)
            }

            Divider().overlay(KotoTheme.editorialSeparator)

            HStack(spacing: 8) {
                Button {
                    HapticService.selection()
                    if let pasted = ClipboardHelper.readString()?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pasted.isEmpty {
                        isInputFocused = false
                        vm.performExplicitTranslate(
                            sourceOverride: pasted,
                            dependencies: dependencies,
                            historyItems: historyItems,
                            modelContext: modelContext
                        )
                    }
                } label: {
                    Label("Dán", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Dán & Dịch")

                Button {
                    HapticService.selection()
                    isInputFocused = false
                    isShowingVoice = true
                } label: {
                    Label("Nói", systemImage: "mic.fill")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.inkSecondary)

                Button {
                    HapticService.selection()
                    isInputFocused = false
                    isShowingOCR = true
                } label: {
                    Label("OCR", systemImage: "text.viewfinder")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.inkSecondary)

                if vm.direction == .jaToVi && !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    InlineAudioButton(target: .sentence(vm.inputText))
                }

                Spacer()

                if !vm.inputText.isEmpty {
                    Button {
                        vm.clearAllInputAndOutput()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticService.impact(.light)
                    isInputFocused = false
                    vm.performExplicitTranslate(
                        dependencies: dependencies,
                        historyItems: historyItems,
                        modelContext: modelContext
                    )
                } label: {
                    Text(vm.isTranslating ? "Đang dịch..." : "Dịch")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.nintendoKeycap(
                    color: KotoTheme.aizomeIndigo,
                    foreground: .white,
                    cornerRadius: 12
                ))
                .disabled(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .nintendoCard(cornerRadius: 20)
    }

    // MARK: - Translated Output Card

    private var translatedOutputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Bản dịch • \(vm.direction.targetLabel)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)

                if let badge = vm.activeEngineBadge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                }

                Spacer()

                if vm.direction == .viToJa && !vm.translatedText.isEmpty {
                    InlineAudioButton(target: .sentence(vm.translatedText))
                }

                if !vm.translatedText.isEmpty {
                    Button {
                        HapticService.selection()
                        ClipboardHelper.copy(vm.translatedText)
                        vm.didCopy = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            vm.didCopy = false
                        }
                    } label: {
                        Label(vm.didCopy ? "Đã chép" : "Chép", systemImage: vm.didCopy ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(vm.didCopy ? KotoTheme.jlptColor(for: 5) : KotoTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if vm.isTranslating && vm.translatedText.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang dịch câu...")
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .padding(.vertical, 6)
            }

            if !vm.translatedText.isEmpty {
                Text(vm.translatedText)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage = vm.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nintendoCard(cornerRadius: 16, borderColor: KotoTheme.aizomeIndigo.opacity(0.32))
    }

    // MARK: - Hybrid Furigana + Clickable Breakdown Section

    private var interactiveBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader("Phân tích câu", systemImage: "text.magnifyingglass", trailingText: "Chạm từ để tra")

            FlowLayout(horizontalSpacing: 6, verticalSpacing: 10) {
                ForEach(vm.analyzedTokens) { token in
                    if token.isLookupEligible {
                        Button {
                            vm.openTokenInspector(token, database: dependencies.database)
                        } label: {
                            FuriganaText(
                                segments: token.furiganaSegments,
                                fallbackText: token.surface,
                                baseFont: .title3.weight(.semibold),
                                rubyFont: .caption2.weight(.medium)
                            )
                            .foregroundStyle(categoryColor(token.category))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(categoryColor(token.category).opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.tactile)
                    } else {
                        Text(token.surface)
                            .font(.title3)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .padding(.vertical, 6)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nintendoCard(cornerRadius: 16)

            let clickableTokens = vm.analyzedTokens.filter(\.isLookupEligible)
            if !clickableTokens.isEmpty {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(clickableTokens) { token in
                        let c = categoryColor(token.category)
                        Button {
                            vm.openTokenInspector(token, database: dependencies.database)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(token.surface)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                    if !token.hanViet.isEmpty {
                                        Text(token.hanViet)
                                            .font(.system(size: 10, weight: .bold, design: .rounded))
                                            .foregroundStyle(KotoTheme.hanVietAccent)
                                    }
                                    Text(token.category.labelVi)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(c)
                                }
                                if !token.shortGlossVi.isEmpty {
                                    Text(token.shortGlossVi)
                                        .font(.caption2)
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(c.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(c.opacity(0.30), lineWidth: 1.0)
                            )
                        }
                        .buttonStyle(.tactile)
                    }
                }
            }
        }
    }

    private func deleteHistoryItem(_ item: TranslationHistoryItem) {
        HapticService.selection()
        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
            modelContext.delete(item)
            try? modelContext.save()
        }
    }

    private func clearAllHistory() {
        HapticService.impact(.light)
        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
            for item in historyItems {
                modelContext.delete(item)
            }
            try? modelContext.save()
        }
    }

    private func categoryColor(_ category: SentenceTokenCategory) -> Color {
        switch category {
        case .noun: return KotoTheme.aizomeIndigo
        case .verb: return KotoTheme.jlptColor(for: 5)
        case .adjective: return KotoTheme.jlptColor(for: 3)
        case .particle: return KotoTheme.hanVietAccent
        case .expression: return KotoTheme.jlptColor(for: 1)
        case .punctuation, .other: return KotoTheme.inkSecondary
        }
    }
}

// MARK: - Token Breakdown Inspector Sheet

private struct TokenBreakdownDetailSheet: View {
    let token: AnalyzedSentenceToken
    let fallbackKanji: KanjiEntry?
    let onOpenFullEntry: (DictionarySelection) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    Text(token.surface)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)

                    VStack(alignment: .leading, spacing: 3) {
                        if !token.reading.isEmpty && token.reading != token.surface {
                            Text(token.reading)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        HStack(spacing: 6) {
                            if !token.hanViet.isEmpty {
                                HanVietBadge(token.hanViet)
                            }
                            if let jlpt = token.vocabEntry?.jlptLabel ?? fallbackKanji?.jlptLabel {
                                JLPTBadge(label: jlpt)
                            }
                            Text(token.category.labelVi)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                        }
                    }

                    Spacer()

                    InlineAudioButton(target: .word(token.reading.isEmpty ? token.surface : token.reading))
                }

                Divider().overlay(KotoTheme.editorialSeparator)

                if let vocab = token.vocabEntry {
                    Text(vocab.cleanMeaningsVi)
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkPrimary)

                    HStack(spacing: 12) {
                        BookmarkButton(
                            payload: BookmarkPayload(
                                entryType: .vocab,
                                entryID: vocab.id,
                                headword: vocab.headword,
                                reading: vocab.reading,
                                hanViet: vocab.hanViet,
                                meaningSummary: vocab.cleanPrimaryGlossVi
                            )
                        )

                        Button {
                            onOpenFullEntry(.vocab(vocab))
                        } label: {
                            Label("Xem chi tiết", systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white))
                    }
                } else if let kanji = fallbackKanji {
                    Text(kanji.cleanMeaningVi)
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkPrimary)

                    Button {
                        onOpenFullEntry(.kanji(kanji))
                    } label: {
                        Label("Xem chi tiết Hán tự", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white))
                } else {
                    Text(token.shortGlossVi.isEmpty ? "Thành phần ngữ pháp hoặc trợ từ tiếng Nhật." : token.shortGlossVi)
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                Spacer()
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AmbientCanvasView())
            .navigationTitle("Phân tích từ")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Swift 6 Safe Apple Translation Bridge

private struct NativeTranslationBridgeModifier: ViewModifier {
    let sourceCode: String
    let targetCode: String
    let triggerID: Int
    let sourceText: String
    let onCompleted: @MainActor (String, Result<String, Error>) -> Void

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            content.modifier(NativeTranslationAvailableModifier(
                sourceCode: sourceCode,
                targetCode: targetCode,
                triggerID: triggerID,
                sourceText: sourceText,
                onCompleted: onCompleted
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
private struct NativeTranslationAvailableModifier: ViewModifier {
    let sourceCode: String
    let targetCode: String
    let triggerID: Int
    let sourceText: String
    let onCompleted: @MainActor (String, Result<String, Error>) -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: triggerID) { _, _ in
                let src = Locale.Language(identifier: sourceCode)
                let dst = Locale.Language(identifier: targetCode)
                if var existing = configuration, existing.source == src, existing.target == dst {
                    existing.invalidate()
                    configuration = existing
                } else {
                    configuration = TranslationSession.Configuration(source: src, target: dst)
                }
            }
            .modifier(NonisolatedTranslationTaskWrapper(
                configuration: configuration,
                sourceText: sourceText,
                onCompleted: onCompleted
            ))
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct NonisolatedTranslationTaskWrapper: ViewModifier {
    let configuration: TranslationSession.Configuration?
    let sourceText: String
    let onCompleted: @MainActor (String, Result<String, Error>) -> Void

    nonisolated func body(content: Content) -> some View {
        let text = sourceText
        let callback = onCompleted
        content.translationTask(configuration) { session in
            guard !text.isEmpty else { return }
            do {
                let response = try await session.translate(text)
                await callback(text, .success(response.targetText))
            } catch {
                await callback(text, .failure(error))
            }
        }
    }
}
#endif
