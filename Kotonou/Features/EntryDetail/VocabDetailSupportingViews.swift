import SwiftUI
#if canImport(Translation)
import Translation
#endif

struct VocabSenseCard: View {
    let index: Int
    let sense: VocabSense

    var body: some View {
        let translatedPOS = POSTagTranslator.translatedUnique(sense.pos)
        let cleanGlosses = sense.glossVi
            .flatMap { raw -> [String] in
                let stripped = VocabEntry.stripEnglishMarker(raw)
                return stripped.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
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
                Text("\(index + 1).")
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
                                Text("•").font(.caption.bold()).foregroundStyle(KotoTheme.aizomeIndigo)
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
                Text(notes).font(.caption).foregroundStyle(KotoTheme.inkSecondary).padding(.leading, 20)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nintendoCard(cornerRadius: 14)
    }
}

struct VocabExamplesSection: View {
    let viewModel: VocabDetailViewModel
    let canShowAIButton: Bool
    let onSelectKanji: ((KanjiEntry) -> Void)?
    let onSelectEntry: ((DictionarySelection) -> Void)?
    let onGenerateAI: () -> Void

    @Environment(AppDependencies.self) private var dependencies
    @AppStorage("showFuriganaByDefault") private var showExampleFurigana: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offlineExampleTrigger: Int = 0
    @State private var offlineExampleTarget: ExampleSentence?
    @State private var showAllExamples = false

    var body: some View {
        let totalCount = viewModel.examples.count + viewModel.aiExamples.count
        let isOnline = dependencies.networkMonitor.isConnected
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DetailSectionHeader("Ví dụ minh hoạ", systemImage: "quote.bubble", trailingText: totalCount > 0 ? "\(totalCount)" : nil)
                Spacer()
                if !viewModel.examples.isEmpty {
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            showExampleFurigana.toggle()
                        }
                    } label: {
                        Text("ふりがな")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(showExampleFurigana ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .liquidGlassPill(
                                tint: showExampleFurigana ? KotoTheme.aizomeIndigo.opacity(0.20) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel(showExampleFurigana ? "Ẩn Furigana ví dụ" : "Hiện Furigana ví dụ")
                }
                if viewModel.untranslatedEnglishExamples.count >= 2 {
                    Button {
                        HapticService.selection()
                        if !isOnline {
                            dependencies.islandToastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
                            return
                        }
                        Task { await viewModel.translateAllEnglishExamples(dependencies: dependencies) }
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.isTranslatingAllExamples {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "translate").font(.caption2.weight(.bold))
                            }
                            Text(viewModel.isTranslatingAllExamples ? "Đang dịch..." : "Dịch tất cả")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isTranslatingAllExamples)
                }
                if canShowAIButton && viewModel.aiExamples.isEmpty {
                    Button(action: onGenerateAI) {
                        HStack(spacing: 4) {
                            if viewModel.isGeneratingAIExamples {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles").font(.caption2.weight(.bold))
                            }
                            Text(viewModel.isGeneratingAIExamples ? "Đang tạo..." : "Tạo thêm ví dụ AI")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                        .opacity(!isOnline && !viewModel.isGeneratingAIExamples ? 0.68 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isGeneratingAIExamples)
                }
            }
            .padding(.top, 4)

            if let aiErr = viewModel.aiExamplesError {
                Text(aiErr).font(.caption2).foregroundStyle(KotoTheme.hanVietAccent)
            }
            if let exErr = viewModel.exampleTranslationError {
                Text(exErr).font(.caption2).foregroundStyle(KotoTheme.hanVietAccent)
            }

            let displayedExamples = showAllExamples ? viewModel.examples : Array(viewModel.examples.prefix(4))
            ForEach(displayedExamples) { ex in
                let isEnglish = ExampleLanguageDetector.needsVietnameseTranslation(ex.viText)
                let translated = viewModel.translatedExamples[ex.id]
                let showingOriginal = viewModel.toggledOriginalExampleIDs.contains(ex.id)
                let isTranslatingThis = viewModel.translatingExampleIDs.contains(ex.id)

                HStack(alignment: .top, spacing: 10) {
                    Rectangle().fill(KotoTheme.aizomeIndigo.opacity(0.45)).frame(width: 2.5).clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 5) {
                        InteractiveJapaneseText(
                            text: ex.jpText,
                            font: .subheadline.weight(.medium),
                            baseFontSize: 15.5,
                            baseFontWeight: .medium,
                            highlightedSubstring: viewModel.entry.headword,
                            precomputedFuriganaSegments: ex.furiganaSegments,
                            showsFuriganaToggle: false,
                            externalShowFurigana: showExampleFurigana
                        ) { sel in
                            if let onSelectEntry { onSelectEntry(sel) } else if case .kanji(let k) = sel { onSelectKanji?(k) }
                        }

                        if let regLabel = ex.registerDisplayLabel {
                            Text(regLabel)
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                        }

                        if let translated {
                            Text(translated.text)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(KotoTheme.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if showingOriginal {
                                Text(VocabEntry.stripEnglishMarker(ex.viText))
                                    .font(.caption2)
                                    .foregroundStyle(KotoTheme.inkTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack(spacing: 8) {
                                Text(translated.source.badgeLabel)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                                Button {
                                    HapticService.selection()
                                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                        viewModel.toggleOriginalExample(id: ex.id)
                                    }
                                } label: {
                                    Text(showingOriginal ? "Ẩn bản gốc" : "Xem bản tiếng Anh")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(KotoTheme.aizomeIndigo)
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Text(VocabEntry.stripEnglishMarker(ex.viText))
                                .font(.caption)
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if isEnglish {
                                Button {
                                    HapticService.selection()
                                    Task {
                                        let resolved = await viewModel.translateExample(ex, dependencies: dependencies)
                                        if !resolved {
                                            #if canImport(Translation)
                                            if #available(iOS 18.0, macOS 15.0, *) {
                                                offlineExampleTarget = ex
                                                offlineExampleTrigger &+= 1
                                            } else {
                                                viewModel.markOfflineExampleTranslationFailed(for: ex, toastManager: dependencies.islandToastManager)
                                            }
                                            #else
                                            viewModel.markOfflineExampleTranslationFailed(for: ex, toastManager: dependencies.islandToastManager)
                                            #endif
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if isTranslatingThis {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "translate").font(.caption2.weight(.bold))
                                        }
                                        Text(isTranslatingThis ? "Đang dịch..." : "Dịch sang tiếng Việt")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                }
                                .buttonStyle(.plain)
                                .disabled(isTranslatingThis)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    InlineAudioButton(target: .sentence(ex.jpText))
                }
            }

            if viewModel.examples.count > 4 {
                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                        showAllExamples.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAllExamples ? "Thu gọn ví dụ" : "Xem thêm \(viewModel.examples.count - 4) ví dụ")
                            .font(.caption.weight(.bold))
                        Image(systemName: showAllExamples ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.12), interactive: true)
                }
                .buttonStyle(.tactile)
            }

            ForEach(viewModel.aiExamples) { aiEx in
                HStack(alignment: .top, spacing: 10) {
                    Rectangle().fill(KotoTheme.hanVietAccent.opacity(0.55)).frame(width: 2.5).clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 4) {
                        FuriganaText(
                            surface: aiEx.japanese,
                            reading: aiEx.reading,
                            baseFont: .subheadline.weight(.medium),
                            rubyFont: .system(size: 9.5, weight: .medium),
                            rubyColor: KotoTheme.inkSecondary,
                            textColor: KotoTheme.inkPrimary,
                            baseFontSize: 15,
                            baseFontWeight: .medium
                        )
                        Text(aiEx.vietnamese).font(.caption).foregroundStyle(KotoTheme.inkSecondary)
                    }
                    Spacer(minLength: 4)
                    InlineAudioButton(target: .sentence(aiEx.japanese))
                }
                .padding(10)
                .nintendoCard(cornerRadius: 12)
            }
        }
        .modifier(VocabGlossOfflineBridge(
            triggerID: offlineExampleTrigger,
            sourceText: VocabEntry.stripEnglishMarker(offlineExampleTarget?.viText ?? "")
        ) { result in
            guard let target = offlineExampleTarget else { return }
            switch result {
            case .success(let translated):
                Task { await viewModel.recordOfflineExampleTranslation(translated, for: target, dependencies: dependencies) }
            case .failure:
                viewModel.markOfflineExampleTranslationFailed(for: target, toastManager: dependencies.islandToastManager)
            }
        })
    }
}

struct VocabKanjiBreakdownStrip: View {
    let kanjiList: [KanjiEntry]
    let onSelectKanji: (KanjiEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailSectionHeader("Hán tự thành phần", systemImage: "character.ja", trailingText: "\(kanjiList.count) chữ")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(kanjiList) { kanji in
                        Button {
                            HapticService.selection()
                            onSelectKanji(kanji)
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
}

struct VocabRelatedWordsList: View {
    let words: [VocabEntry]
    let onSelectVocab: (VocabEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader("Từ liên quan", systemImage: "link", trailingText: "\(words.count)")
            VStack(spacing: 0) {
                ForEach(Array(words.enumerated()), id: \.element.id) { idx, word in
                    Button {
                        HapticService.selection()
                        onSelectVocab(word)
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
                    if idx < words.count - 1 {
                        Divider().overlay(KotoTheme.editorialSeparator)
                    }
                }
            }
        }
    }
}

struct VocabAudioPillButton: View {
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

struct VocabGlossOfflineBridge: ViewModifier {
    let triggerID: Int
    let sourceText: String
    let onResult: @MainActor (Result<String, Error>) -> Void

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            content.modifier(VocabGlossOfflineAvailableWrapper(
                triggerID: triggerID,
                sourceText: sourceText,
                onResult: onResult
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
private struct VocabGlossOfflineAvailableWrapper: ViewModifier {
    let triggerID: Int
    let sourceText: String
    let onResult: @MainActor (Result<String, Error>) -> Void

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
            .modifier(VocabGlossOfflineTaskRunner(
                configuration: configuration,
                sourceText: sourceText,
                onResult: onResult
            ))
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct VocabGlossOfflineTaskRunner: ViewModifier {
    nonisolated(unsafe) let configuration: TranslationSession.Configuration?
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
