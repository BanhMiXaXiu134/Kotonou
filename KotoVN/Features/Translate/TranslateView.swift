import SwiftData
import SwiftUI
#if canImport(Translation)
import Translation
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public enum TranslateDirection: String, CaseIterable, Identifiable, Sendable {
    case jaToVi = "ja-vi"
    case viToJa = "vi-ja"

    public var id: String { rawValue }

    public var sourceCode: String {
        self == .jaToVi ? "ja" : "vi"
    }

    public var targetCode: String {
        self == .jaToVi ? "vi" : "ja"
    }

    public var sourceLabel: String {
        self == .jaToVi ? "Tiếng Nhật" : "Tiếng Việt"
    }

    public var targetLabel: String {
        self == .jaToVi ? "Tiếng Việt" : "Tiếng Nhật"
    }

    public var toggled: TranslateDirection {
        self == .jaToVi ? .viToJa : .jaToVi
    }
}

private final class TranslationCacheBox: NSObject {
    let translatedText: String
    init(_ translatedText: String) {
        self.translatedText = translatedText
    }
}

private final class TranslationResultCache: @unchecked Sendable {
    static let shared = TranslationResultCache()
    private let cache: NSCache<NSString, TranslationCacheBox> = {
        let c = NSCache<NSString, TranslationCacheBox>()
        c.countLimit = 256
        return c
    }()

    func get(direction: TranslateDirection, source: String) -> String? {
        cache.object(forKey: "\(direction.rawValue)|\(source)" as NSString)?.translatedText
    }

    func set(_ translated: String, direction: TranslateDirection, source: String) {
        cache.setObject(TranslationCacheBox(translated), forKey: "\(direction.rawValue)|\(source)" as NSString)
    }
}

/// Japanese <-> Vietnamese Sentence Translator & Parallel Hybrid Word Analyzer.
public struct TranslateView: View {
    public var initialText: String
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \TranslationHistoryItem.createdAt, order: .reverse) private var historyItems: [TranslationHistoryItem]

    @State private var direction: TranslateDirection = .jaToVi
    @State private var inputText: String = ""
    @State private var translatedText: String = ""
    @State private var isTranslating = false
    @State private var errorMessage: String?
    @State private var activeEngineBadge: String?
    @State private var didCopy = false

    @State private var analyzedTokens: [AnalyzedSentenceToken] = []
    @State private var selectedToken: AnalyzedSentenceToken?
    @State private var fallbackKanjiForSelectedToken: KanjiEntry?

    @State private var isShowingVoice = false
    @State private var isShowingOCR = false

    @State private var translationTask: Task<Void, Never>?
    @State private var debounceTranslateTask: Task<Void, Never>?
    @State private var analysisTask: Task<Void, Never>?
    @State private var translationGeneration: UInt64 = 0
    @State private var suppressNextAutoDebounce = false

    @State private var isNativePackInstalled = false
    #if canImport(Translation)
    @State private var nativeConfigVersion = 0
    @State private var pendingNativeSource: String = ""
    #endif

    private static let httpTranslateSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 4.0
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: cfg)
    }()

    public init(
        initialText: String = "",
        onSelectEntry: ((DictionarySelection) -> Void)? = nil
    ) {
        self.initialText = initialText
        self.onSelectEntry = onSelectEntry
        self._inputText = State(initialValue: initialText)
    }

    private var japaneseAnalysisTarget: String {
        direction == .jaToVi ? inputText : translatedText
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                directionHeaderBar

                sourceInputCard

                if isTranslating || !translatedText.isEmpty || errorMessage != nil {
                    translatedOutputCard
                }

                if !analyzedTokens.isEmpty {
                    interactiveBreakdownSection
                }

                if !historyItems.isEmpty {
                    historySection
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .adaptiveSoftScrollEdgeEffect()
        .background(LiquidGlassBackdrop())
        .navigationTitle("Dịch câu")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: direction) {
            await checkNativeTranslationAvailability()
        }
        .onChange(of: initialText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                suppressNextAutoDebounce = true
                direction = .jaToVi
                inputText = trimmed
                triggerTranslation()
            }
        }
        .onChange(of: inputText) { _, newValue in
            if suppressNextAutoDebounce {
                suppressNextAutoDebounce = false
                return
            }
            scheduleDebouncedTranslation(for: newValue)
        }
        .onChange(of: japaneseAnalysisTarget) { _, newTarget in
            scheduleSentenceAnalysis(newTarget, immediate: false)
        }
        .task {
            let trimmed = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && translatedText.isEmpty {
                suppressNextAutoDebounce = true
                inputText = trimmed
                scheduleSentenceAnalysis(trimmed, immediate: true)
                triggerTranslation()
            }
        }
        .sheet(isPresented: $isShowingVoice) {
            VoiceInputSheetView { spoken in
                suppressNextAutoDebounce = true
                inputText = spoken
                scheduleSentenceAnalysis(spoken, immediate: true)
                triggerTranslation()
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isShowingOCR) {
            OCRScannerView(
                onSelectWord: { word in
                    Task {
                        if let entry = try? await dependencies.database?.searchVocab(query: word, limit: 1).first {
                            onSelectEntry?(.vocab(entry))
                        }
                    }
                },
                onTranslateText: { text in
                    suppressNextAutoDebounce = true
                    direction = .jaToVi
                    inputText = text
                    scheduleSentenceAnalysis(text, immediate: true)
                    triggerTranslation()
                }
            )
        }
        #else
        .sheet(isPresented: $isShowingOCR) {
            OCRScannerView(
                onSelectWord: { word in
                    Task {
                        if let entry = try? await dependencies.database?.searchVocab(query: word, limit: 1).first {
                            onSelectEntry?(.vocab(entry))
                        }
                    }
                },
                onTranslateText: { text in
                    suppressNextAutoDebounce = true
                    direction = .jaToVi
                    inputText = text
                    scheduleSentenceAnalysis(text, immediate: true)
                    triggerTranslation()
                }
            )
        }
        #endif
        .sheet(item: $selectedToken) { token in
            TokenBreakdownDetailSheet(
                token: token,
                fallbackKanji: fallbackKanjiForSelectedToken,
                onOpenFullEntry: { selection in
                    selectedToken = nil
                    onSelectEntry?(selection)
                }
            )
            #if os(iOS)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            #endif
        }
        .modifier(NativeTranslationBridgeModifier(
            sourceCode: direction.sourceCode,
            targetCode: direction.targetCode,
            triggerID: nativeConfigVersion,
            sourceText: pendingNativeSource,
            onCompleted: { completedSource, result in
                let activeSource = pendingNativeSource
                guard completedSource == activeSource else { return }
                switch result {
                case .success(let text):
                    finalizeTranslationSuccess(
                        text,
                        source: completedSource,
                        engineLabel: "Apple Offline",
                        persistHistory: true
                    )
                case .failure:
                    let gen = translationGeneration
                    translationTask?.cancel()
                    translationTask = Task {
                        await runHTTPFallbackTranslation(source: completedSource, generation: gen)
                    }
                }
            }
        ))
    }

    // MARK: - Direction Bar

    private var directionHeaderBar: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Text(direction.sourceLabel)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .liquidGlassPill()

                Button {
                    HapticService.selection()
                    cancelInFlightTranslation()
                    withAnimation(reduceMotion ? nil : Motion.snappy) {
                        direction = direction.toggled
                        if !translatedText.isEmpty {
                            let prev = inputText
                            suppressNextAutoDebounce = true
                            inputText = translatedText
                            translatedText = prev
                        }
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .frame(width: 40, height: 36)
                        .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Đổi chiều dịch")

                Text(direction.targetLabel)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .liquidGlassPill()
            }
        }
    }

    // MARK: - Source Input Card

    private var sourceInputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if inputText.isEmpty {
                    Text(direction == .jaToVi
                         ? "Nhập hoặc dán câu tiếng Nhật cần dịch & phân tích..."
                         : "Nhập câu tiếng Việt để dịch sang tiếng Nhật...")
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkTertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $inputText)
                    .font(.body)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 104, maxHeight: 165)
            }

            Divider().overlay(KotoTheme.editorialSeparator)

            HStack(spacing: 8) {
                Button {
                    HapticService.selection()
                    pasteInput()
                } label: {
                    Label("Dán", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                Button {
                    HapticService.selection()
                    isShowingVoice = true
                } label: {
                    Label("Nói", systemImage: "mic.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                Button {
                    HapticService.selection()
                    isShowingOCR = true
                } label: {
                    Label("OCR", systemImage: "text.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(KotoTheme.aizomeIndigo)

                if direction == .jaToVi && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    InlineAudioButton(target: .sentence(inputText))
                }

                Spacer()

                if !inputText.isEmpty {
                    Button {
                        cancelInFlightTranslation()
                        analysisTask?.cancel()
                        inputText = ""
                        translatedText = ""
                        analyzedTokens = []
                        errorMessage = nil
                        activeEngineBadge = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticService.impact(.light)
                    debounceTranslateTask?.cancel()
                    triggerTranslation()
                } label: {
                    Text(isTranslating ? "Đang dịch..." : "Dịch ngay")
                        .font(.subheadline.weight(.semibold))
                }
                .adaptiveGlassButtonStyle(prominent: true)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.9)
        )
    }

    // MARK: - Translated Output Card

    private var translatedOutputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Bản dịch • \(direction.targetLabel)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)

                if let badge = activeEngineBadge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                }

                Spacer()

                if direction == .viToJa && !translatedText.isEmpty {
                    InlineAudioButton(target: .sentence(translatedText))
                }

                if !translatedText.isEmpty {
                    Button {
                        HapticService.selection()
                        ClipboardHelper.copy(translatedText)
                        didCopy = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            didCopy = false
                        }
                    } label: {
                        Label(didCopy ? "Đã chép" : "Chép", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(didCopy ? KotoTheme.jlptColor(for: 5) : KotoTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if isTranslating && translatedText.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang dịch câu...")
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .padding(.vertical, 6)
            }

            if !translatedText.isEmpty {
                Text(translatedText)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(KotoTheme.aizomeIndigo.opacity(0.24), lineWidth: 1)
        )
    }

    // MARK: - Hybrid Furigana + Clickable Breakdown Section

    private var interactiveBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader("Phân tích câu", systemImage: "text.magnifyingglass", trailingText: "Chạm từ để tra")

            // Ruby Furigana flow
            FlowLayout(horizontalSpacing: 6, verticalSpacing: 10) {
                ForEach(analyzedTokens) { token in
                    if token.isLookupEligible {
                        Button {
                            openTokenInspector(token)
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
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
            )

            // Color-coded POS chips
            let clickableTokens = analyzedTokens.filter(\.isLookupEligible)
            if !clickableTokens.isEmpty {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(clickableTokens) { token in
                        let c = categoryColor(token.category)
                        Button {
                            openTokenInspector(token)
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
                            .background(c.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(c.opacity(0.28), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.tactile)
                    }
                }
            }
        }
    }

    // MARK: - Translation History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DetailSectionHeader("Lịch sử dịch gần đây", systemImage: "clock")
                Button("Xoá") {
                    for item in historyItems {
                        modelContext.delete(item)
                    }
                    try? modelContext.save()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(KotoTheme.hanVietAccent)
                .buttonStyle(.plain)
            }

            VStack(spacing: 8) {
                ForEach(historyItems.prefix(10)) { item in
                    Button {
                        HapticService.selection()
                        cancelInFlightTranslation()
                        suppressNextAutoDebounce = true
                        direction = TranslateDirection(rawValue: item.directionRaw) ?? .jaToVi
                        inputText = item.sourceText
                        translatedText = item.translatedText
                        activeEngineBadge = "Lịch sử"
                        errorMessage = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.sourceText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(KotoTheme.inkPrimary)
                                .lineLimit(1)
                            Text(item.translatedText)
                                .font(.caption)
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .lineLimit(1)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
    }

    // MARK: - Actions & Concurrent Translation / Analysis Pipeline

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

    private func pasteInput() {
        #if os(macOS)
        if let str = NSPasteboard.general.string(forType: .string) {
            inputText = str
        }
        #else
        if let str = UIPasteboard.general.string {
            inputText = str
        }
        #endif
    }

    private func cancelInFlightTranslation() {
        debounceTranslateTask?.cancel()
        debounceTranslateTask = nil
        translationTask?.cancel()
        translationTask = nil
        translationGeneration &+= 1
        isTranslating = false
    }

    private func scheduleDebouncedTranslation(for raw: String) {
        debounceTranslateTask?.cancel()
        translationTask?.cancel()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isTranslating = false
            translatedText = ""
            activeEngineBadge = nil
            errorMessage = nil
            return
        }

        // 0ms cache hit immediately renders without waiting for debounce
        if let cached = cachedTranslation(for: trimmed, dir: direction) {
            finalizeTranslationSuccess(cached, source: trimmed, engineLabel: "Bộ nhớ đệm", persistHistory: false)
            return
        }

        debounceTranslateTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            triggerTranslation()
        }
    }

    private func cachedTranslation(for source: String, dir: TranslateDirection) -> String? {
        if let mem = TranslationResultCache.shared.get(direction: dir, source: source) {
            return mem
        }
        if let hist = historyItems.first(where: { $0.directionRaw == dir.rawValue && $0.sourceText == source }) {
            TranslationResultCache.shared.set(hist.translatedText, direction: dir, source: source)
            return hist.translatedText
        }
        return nil
    }

    private func checkNativeTranslationAvailability() async {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            let availability = LanguageAvailability()
            let status = await availability.status(
                from: Locale.Language(identifier: direction.sourceCode),
                to: Locale.Language(identifier: direction.targetCode)
            )
            isNativePackInstalled = (status == .installed)
            return
        }
        #endif
        isNativePackInstalled = false
    }

    private func triggerTranslation() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        translationTask?.cancel()
        translationGeneration &+= 1
        let activeGen = translationGeneration

        if let cached = cachedTranslation(for: trimmed, dir: direction) {
            finalizeTranslationSuccess(cached, source: trimmed, engineLabel: "Bộ nhớ đệm", persistHistory: false)
            return
        }

        errorMessage = nil
        isTranslating = true

        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *), isNativePackInstalled {
            pendingNativeSource = trimmed
            nativeConfigVersion &+= 1
            return
        }
        #endif

        translationTask = Task {
            await runHTTPFallbackTranslation(source: trimmed, generation: activeGen)
        }
    }

    private func runHTTPFallbackTranslation(source: String, generation: UInt64) async {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, generation == translationGeneration else {
            if generation == translationGeneration { isTranslating = false }
            return
        }
        guard var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
            if generation == translationGeneration { finishTranslationFailure() }
            return
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: direction.sourceCode),
            URLQueryItem(name: "tl", value: direction.targetCode),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components.url else {
            if generation == translationGeneration { finishTranslationFailure() }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 2.5

        do {
            let (data, response) = try await Self.httpTranslateSession.data(for: request)
            guard !Task.isCancelled, generation == translationGeneration else { return }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                  let sentences = json.first as? [Any] else {
                finishTranslationFailure()
                return
            }

            let joined = sentences.compactMap { seg -> String? in
                guard let pair = seg as? [Any] else { return nil }
                return pair.first as? String
            }.joined()

            let clean = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                finishTranslationFailure()
            } else {
                finalizeTranslationSuccess(clean, source: trimmed, engineLabel: "Trực tuyến", persistHistory: true)
            }
        } catch is CancellationError {
            return
        } catch {
            if generation == translationGeneration {
                finishTranslationFailure()
            }
        }
    }

    private func finalizeTranslationSuccess(
        _ output: String,
        source: String,
        engineLabel: String,
        persistHistory: Bool
    ) {
        let clean = output.trimmingCharacters(in: .whitespacesAndNewlines)
        translatedText = clean
        activeEngineBadge = engineLabel
        isTranslating = false
        errorMessage = nil

        guard !source.isEmpty, !clean.isEmpty else { return }
        TranslationResultCache.shared.set(clean, direction: direction, source: source)

        if persistHistory,
           historyItems.first?.sourceText != source || historyItems.first?.translatedText != clean {
            modelContext.insert(
                TranslationHistoryItem(
                    sourceText: source,
                    translatedText: clean,
                    directionRaw: direction.rawValue
                )
            )
            try? modelContext.save()
        }
    }

    private func finishTranslationFailure() {
        isTranslating = false
        activeEngineBadge = nil
        errorMessage = "Không thể dịch ngoại tuyến khi chưa tải gói ngôn ngữ Apple Translate hoặc chưa có kết nối mạng."
    }

    private func scheduleSentenceAnalysis(_ text: String, immediate: Bool) {
        analysisTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            analyzedTokens = []
            return
        }
        let tokenizer = dependencies.sentenceTokenizerService
        analysisTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
            }
            let tokens = await tokenizer.tokenize(trimmed)
            guard !Task.isCancelled else { return }
            analyzedTokens = tokens
        }
    }

    private func openTokenInspector(_ token: AnalyzedSentenceToken) {
        HapticService.selection()
        fallbackKanjiForSelectedToken = nil
        selectedToken = token
        if token.vocabEntry == nil, token.surface.count == 1, let db = dependencies.database {
            Task {
                fallbackKanjiForSelectedToken = try? await db.searchKanji(query: token.surface, limit: 1).first
            }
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
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .adaptiveGlassButtonStyle(prominent: true)
                    }
                } else if let kanji = fallbackKanji {
                    Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkPrimary)

                    Button {
                        onOpenFullEntry(.kanji(kanji))
                    } label: {
                        Label("Xem chi tiết Hán tự", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .adaptiveGlassButtonStyle(prominent: true)
                } else {
                    Text(token.shortGlossVi.isEmpty ? "Thành phần ngữ pháp hoặc trợ từ tiếng Nhật." : token.shortGlossVi)
                        .font(.body)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                Spacer()
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LiquidGlassBackdrop())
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
