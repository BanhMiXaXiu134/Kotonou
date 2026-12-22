import SwiftUI
#if canImport(Translation)
import Translation
#endif

public struct GrammarDetailView: View {
    public let entry: GrammarEntry
    public var onSelectEntry: ((DictionarySelection) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showFuriganaByDefault") private var showExampleFurigana: Bool = true
    @AppStorage(KotoSettingsKeys.autoTranslateEnglishEntries) private var autoTranslateEnglishEntries: Bool = false

    @State private var examples: [ExampleSentence] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0
    @State private var grammarTranslator = GrammarTranslationService.shared
    @State private var isTranslatingGrammar = false
    @State private var showVietnameseTranslation = false
    @State private var translationError: String?
    @State private var canFallbackToFree = false
    @State private var selectedEngine: TranslationEnginePreference = .auto
    @State private var didSyncDefaultEngine = false
    @State private var discoveredModels: [DiscoveredGeminiModel] = []
    @State private var isRefreshingModels = false

    @State private var translatedExamples: [Int64: (text: String, source: TranslationEngineSource)] = [:]
    @State private var translatingExampleIDs: Set<Int64> = []
    @State private var toggledOriginalExampleIDs: Set<Int64> = []
    @State private var isTranslatingAllExamples = false
    @State private var exampleTranslationError: String?
    @State private var offlineExampleTrigger = 0
    @State private var offlineExampleTarget: ExampleSentence?
    @State private var nuanceAnalysis: GrammarNuanceAnalysis?
    @State private var isAnalyzingNuance = false
    @State private var nuanceError: String?
    @State private var didAttemptAutoFreeTranslate = false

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

    private var displayedFormation: String {
        if showVietnameseTranslation, let cached = cachedTranslation, !cached.formationVi.isEmpty {
            return cached.formationVi
        }
        return entry.formation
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
        if let translated = translatedExamples[ex.id]?.text, !translated.isEmpty {
            return translated
        }
        if showVietnameseTranslation,
           let cached = cachedTranslation,
           let translatedEx = cached.exampleViByID[ex.id],
           !translatedEx.isEmpty {
            return translatedEx
        }
        return VocabEntry.stripEnglishMarker(ex.viText)
    }

    private func resolvedExampleTranslation(_ ex: ExampleSentence) -> (text: String, source: TranslationEngineSource?)? {
        if let direct = translatedExamples[ex.id] {
            return (direct.text, direct.source)
        }
        if showVietnameseTranslation,
           let cached = cachedTranslation,
           let translatedEx = cached.exampleViByID[ex.id],
           !translatedEx.isEmpty {
            return (translatedEx, cached.engineSource)
        }
        return nil
    }

    private var untranslatedEnglishExamples: [ExampleSentence] {
        examples.filter { ex in
            ExampleLanguageDetector.needsVietnameseTranslation(ex.viText)
                && resolvedExampleTranslation(ex) == nil
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                Divider().overlay(KotoTheme.editorialSeparator)

                explanationSection

                Divider().overlay(KotoTheme.editorialSeparator)
                nuanceAndRelatedSection

                Divider().overlay(KotoTheme.editorialSeparator)

                examplesSection
            }
            .id(entry.id)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            .animation(Motion.adaptiveGentle(reduceMotion: reduceMotion), value: entry.id)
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
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let isPinned = dependencies.studyPinManager.isPinned(kind: .grammar, entryID: String(entry.id))
                Button {
                    HapticService.selection()
                    Task {
                        let outcome = await dependencies.studyPinManager.togglePin(
                            kind: .grammar,
                            entryID: String(entry.id),
                            term: entry.pattern,
                            reading: entry.patternKana,
                            meaningVi: displayedShortMeaning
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
            dependencies.searchHistoryStore.recordSelection(.grammar(entry))
            if !didSyncDefaultEngine {
                selectedEngine = dependencies.geminiConfigStore.defaultEnginePreference
                didSyncDefaultEngine = true
            }
            translationError = nil
            canFallbackToFree = false
            isTranslatingGrammar = false
            translatedExamples = [:]
            translatingExampleIDs = []
            toggledOriginalExampleIDs = []
            exampleTranslationError = nil
            await loadExamples()
            nuanceAnalysis = await dependencies.translationRouter.cachedGrammarNuance(grammarID: entry.id)
            if grammarTranslator.cachedTranslation(for: entry.id) != nil {
                showVietnameseTranslation = true
            } else {
                showVietnameseTranslation = false
            }
            await checkNativeTranslationAvailability()
            if let snapshot = await dependencies.geminiCatalogService.cachedSnapshot() {
                discoveredModels = snapshot.models
            }
            // Opt-in auto-localization only (default OFF, strictly allowGemini: false!)
            if !didAttemptAutoFreeTranslate,
               let autoTranslated = await GrammarTranslationService.autoLocalizeIfOptedIn(
                   entry: entry,
                   examples: examples,
                   autoTranslateEnabled: autoTranslateEnglishEntries,
                   isOnline: dependencies.networkMonitor.isConnected,
                   router: dependencies.translationRouter,
                   cachedLocal: grammarTranslator.cachedTranslation(for: entry.id)
               ),
               grammarTranslator.cachedTranslation(for: entry.id) == nil {
                didAttemptAutoFreeTranslate = true
                grammarTranslator.storeTranslation(autoTranslated, for: entry.id, debounced: true)
                showVietnameseTranslation = true
            }
        }
        .modifier(VocabGlossOfflineBridge(
            triggerID: offlineExampleTrigger,
            sourceText: VocabEntry.stripEnglishMarker(offlineExampleTarget?.viText ?? "")
        ) { result in
            guard let target = offlineExampleTarget else { return }
            switch result {
            case .success(let translated):
                Task { await recordOfflineExampleTranslation(translated, for: target) }
            case .failure:
                translatingExampleIDs.remove(target.id)
                dependencies.islandToastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
            }
        })
        .onChange(of: entry.id) { _, _ in
            isTranslatingGrammar = false
            isAnalyzingNuance = false
            nuanceError = nil
            didAttemptAutoFreeTranslate = false
        }
        .modifier(GrammarNativeTranslationBridge(
            entry: entry,
            examples: examples,
            triggerID: nativeTranslateTrigger,
            onSuccess: { cached in
                grammarTranslator.storeTranslation(cached, for: entry.id)
                let enginePref = selectedEngine
                Task {
                    await dependencies.translationRouter.recordOfflineGrammar(cached, grammarID: entry.id, preference: enginePref)
                }
                isTranslatingGrammar = false
                translationError = nil
                canFallbackToFree = false
                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                    showVietnameseTranslation = true
                }
            },
            onFailure: {
                isTranslatingGrammar = false
                dependencies.islandToastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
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
                if let registerLabel = entry.registerDisplayLabel {
                    Text(registerLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: false)
                }
                Spacer()
            }

            Text(displayedShortMeaning)
                .font(.headline.weight(.semibold))
                .foregroundStyle(KotoTheme.inkPrimary)

            if !displayedFormation.isEmpty {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(KotoTheme.aizomeIndigo)
                        .frame(width: 4)
                        .clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cấu trúc")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KotoTheme.inkSecondary)
                        Text(displayedFormation)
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

                    if showVietnameseTranslation, let cached = cachedTranslation {
                        if let source = cached.engineSource {
                            Text(source.badgeLabel(modelID: cached.modelID))
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(source.isAI ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                        }

                        Menu {
                            Button {
                                HapticService.selection()
                                refreshGrammarTranslation(with: .auto)
                            } label: {
                                Label("Tự động", systemImage: TranslationEnginePreference.auto.systemImage)
                            }

                            Section("Miễn phí & Không giới hạn") {
                                ForEach(TranslationEnginePreference.freeEngines) { engine in
                                    let unavailable = engine == .appleIntelligence && !dependencies.appleFoundationClient.isAvailable
                                    Button {
                                        HapticService.selection()
                                        refreshGrammarTranslation(with: engine)
                                    } label: {
                                        Label(
                                            unavailable ? "\(engine.title) (Chưa hỗ trợ)" : engine.title,
                                            systemImage: engine.systemImage
                                        )
                                    }
                                    .disabled(unavailable)
                                }
                            }

                            Section("AI Chất lượng cao") {
                                ForEach(TranslationEnginePreference.cloudAIEngines) { engine in
                                    Button {
                                        HapticService.selection()
                                        refreshGrammarTranslation(with: engine)
                                    } label: {
                                        Label(
                                            engine.resolvedDisplayLabel(configStore: dependencies.geminiConfigStore),
                                            systemImage: engine.systemImage
                                        )
                                    }
                                }
                            }

                            if !discoveredModels.isEmpty {
                                Section("Mô hình đã khám phá") {
                                    ForEach(discoveredModels.prefix(15)) { model in
                                        Button {
                                            HapticService.selection()
                                            dependencies.geminiConfigStore.customModelID = model.id
                                            refreshGrammarTranslation(with: .customModel)
                                        } label: {
                                            Label(model.id, systemImage: "sparkles")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption2.weight(.bold))
                                Text("Dịch lại")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .liquidGlassCapsule(tint: KotoTheme.aizomeIndigo.opacity(0.12), interactive: true)
                        }
                        .disabled(isTranslatingGrammar)
                        .help("Chọn mô hình dịch lại ngữ pháp")
                        .accessibilityLabel("Dịch lại ngữ pháp")
                    }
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
                VStack(alignment: .leading, spacing: 6) {
                    Text(translationError)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.hanVietAccent)

                    HStack(spacing: 8) {
                        if canFallbackToFree {
                            let freeEngine: TranslationEnginePreference = dependencies.appleFoundationClient.isAvailable ? .appleIntelligence : .googleOnline
                            Button {
                                HapticService.selection()
                                refreshGrammarTranslation(with: freeEngine)
                            } label: {
                                Label("Chuyển sang \(freeEngine.title)", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .liquidGlassCapsule(tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: true)
                            }
                            .buttonStyle(.tactile)
                        }

                        if translationError.contains("404") || translationError.lowercased().contains("model") {
                            Button {
                                HapticService.selection()
                                Task {
                                    isRefreshingModels = true
                                    if let snap = try? await dependencies.geminiCatalogService.refreshCatalog(force: true) {
                                        discoveredModels = snap.models
                                        self.translationError = nil
                                    }
                                    isRefreshingModels = false
                                }
                            } label: {
                                Label(
                                    isRefreshingModels ? "Đang làm mới..." : "Làm mới model",
                                    systemImage: "arrow.clockwise"
                                )
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(KotoTheme.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.tactile)
                            .disabled(isRefreshingModels)
                        }
                    }
                }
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

    private var nuanceAndRelatedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader("Sắc thái & Cách dùng", systemImage: "sparkles")

            if !entry.nuanceVi.isEmpty {
                Text(entry.nuanceVi)
                    .font(.subheadline)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .nintendoCard(cornerRadius: 14)
            }

            if !entry.relatedPatterns.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mẫu liên quan")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(entry.relatedPatterns, id: \.self) { pat in
                            Button {
                                HapticService.selection()
                                Task {
                                    if let target = try? await dependencies.database?.fetchGrammar(byPattern: pat) {
                                        onSelectEntry?(.grammar(target))
                                    }
                                }
                            } label: {
                                Text(pat)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.12), interactive: true)
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                }
            }

            if let analysis = nuanceAnalysis {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                        Text("Phân tích sắc thái AI")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                        Spacer()
                        Text(analysis.source.badgeLabel(modelID: analysis.modelID))
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                    }
                    Text(analysis.nuanceVi)
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !analysis.comparisonVi.isEmpty {
                        Text(analysis.comparisonVi)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nintendoCard(cornerRadius: 14)
            } else {
                let isOnline = dependencies.networkMonitor.isConnected
                Button {
                    HapticService.selection()
                    if !isOnline {
                        dependencies.islandToastManager.show("Cần kết nối mạng để dùng AI", icon: "sparkles", accent: .warning)
                        return
                    }
                    performNuanceAnalysis()
                } label: {
                    HStack(spacing: 6) {
                        if isAnalyzingNuance {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                        }
                        Text(isAnalyzingNuance ? "Đang phân tích sắc thái..." : "Phân tích sắc thái & So sánh AI")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: true)
                    .opacity(!isOnline && !isAnalyzingNuance ? 0.68 : 1.0)
                }
                .buttonStyle(.tactile)
                .disabled(isAnalyzingNuance)
            }

            if let nuanceError {
                Text(nuanceError)
                    .font(.caption2)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }
        }
    }

    private func performNuanceAnalysis() {
        nuanceError = nil
        isAnalyzingNuance = true
        if !dependencies.networkMonitor.isConnected {
            isAnalyzingNuance = false
            dependencies.islandToastManager.show("Cần kết nối mạng để dùng AI", icon: "sparkles", accent: .warning)
            return
        }
        let pref = selectedEngine
        Task {
            let outcome = await dependencies.translationRouter.analyzeGrammarNuance(
                entry: entry,
                relatedPatterns: entry.relatedPatterns,
                preference: pref
            )
            switch outcome {
            case .resolved(let analysis, _):
                nuanceAnalysis = analysis
            case .requiresOfflineBridge(let reason):
                nuanceError = reason
            case .failed(let reason, _):
                nuanceError = reason
            }
            isAnalyzingNuance = false
        }
    }

    private var examplesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DetailSectionHeader("Ví dụ minh hoạ", systemImage: "quote.bubble", trailingText: "\(examples.count)")
                Spacer()
                if untranslatedEnglishExamples.count >= 2 {
                    Button {
                        HapticService.selection()
                        Task { await translateAllEnglishExamples() }
                    } label: {
                        HStack(spacing: 4) {
                            if isTranslatingAllExamples {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "translate").font(.caption2.weight(.bold))
                            }
                            Text(isTranslatingAllExamples ? "Đang dịch..." : "Dịch tất cả")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isTranslatingAllExamples)
                }
                if !examples.isEmpty {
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
            }

            if let exampleTranslationError {
                Text(exampleTranslationError)
                    .font(.caption2)
                    .foregroundStyle(KotoTheme.hanVietAccent)
            }

            if examples.isEmpty {
                Text("Chưa có ví dụ liên kết.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            } else {
                VStack(spacing: 10) {
                    ForEach(examples) { ex in
                        let isEnglish = ExampleLanguageDetector.needsVietnameseTranslation(ex.viText)
                        let resolved = resolvedExampleTranslation(ex)
                        let showingOriginal = toggledOriginalExampleIDs.contains(ex.id)
                        let isTranslatingThis = translatingExampleIDs.contains(ex.id)

                        HStack(alignment: .top, spacing: 10) {
                            Rectangle()
                                .fill(KotoTheme.aizomeIndigo)
                                .frame(width: 3)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 6) {
                                InteractiveJapaneseText(
                                    text: ex.jpText,
                                    font: .body.weight(.semibold),
                                    baseFontSize: 16.5,
                                    baseFontWeight: .semibold,
                                    highlightedSubstring: entry.patternKana,
                                    precomputedFuriganaSegments: ex.furiganaSegments,
                                    showsFuriganaToggle: false,
                                    externalShowFurigana: showExampleFurigana
                                ) { selection in
                                    onSelectEntry?(selection)
                                }

                                if let regLabel = ex.registerDisplayLabel {
                                    Text(regLabel)
                                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                                }

                                if let resolved {
                                    Text(resolved.text)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if showingOriginal && isEnglish {
                                        Text(VocabEntry.stripEnglishMarker(ex.viText))
                                            .font(.caption)
                                            .foregroundStyle(KotoTheme.inkTertiary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if isEnglish {
                                        HStack(spacing: 8) {
                                            if let src = resolved.source {
                                                Text(src.badgeLabel)
                                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                                    .foregroundStyle(KotoTheme.inkSecondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                                            }
                                            Button {
                                                HapticService.selection()
                                                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                                    if showingOriginal {
                                                        toggledOriginalExampleIDs.remove(ex.id)
                                                    } else {
                                                        toggledOriginalExampleIDs.insert(ex.id)
                                                    }
                                                }
                                            } label: {
                                                Text(showingOriginal ? "Ẩn bản gốc" : "Xem bản tiếng Anh")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                } else {
                                    Text(displayedExampleGloss(ex))
                                        .font(.subheadline)
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if isEnglish {
                                        Button {
                                            HapticService.selection()
                                            Task { _ = await translateExampleSentence(ex) }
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
                    dependencies.islandToastManager.show("Đã chép", icon: "doc.on.doc", accent: .success)
                    withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
                        didCopy = true
                    }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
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

        performRoutedGrammarTranslation(preference: selectedEngine, forceRefresh: false)
    }

    private func refreshGrammarTranslation(with engine: TranslationEnginePreference? = nil) {
        if let engine {
            selectedEngine = engine
        }
        performRoutedGrammarTranslation(preference: selectedEngine, forceRefresh: true)
    }

    private func performRoutedGrammarTranslation(preference: TranslationEnginePreference, forceRefresh: Bool) {
        translationError = nil
        canFallbackToFree = false
        isTranslatingGrammar = true

        Task {
            let outcome = await dependencies.translationRouter.translateGrammarFull(
                entry: entry,
                examples: examples,
                preference: preference,
                forceRefresh: forceRefresh
            )
            switch outcome {
            case .resolved(let full, _):
                grammarTranslator.storeTranslation(full, for: entry.id, debounced: !forceRefresh)
                isTranslatingGrammar = false
                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                    showVietnameseTranslation = true
                }
            case .requiresOfflineBridge:
                #if canImport(Translation)
                if #available(iOS 18.0, macOS 15.0, *), isNativePackInstalled {
                    nativeTranslateTrigger &+= 1
                    return
                }
                #endif
                isTranslatingGrammar = false
                dependencies.islandToastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
            case .failed(let reason, let canFallback):
                isTranslatingGrammar = false
                canFallbackToFree = canFallback
                translationError = reason
            }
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

    private func loadExamples() async {
        guard let db = dependencies.database else { return }
        do {
            examples = try await db.fetchExamples(forGrammarID: entry.id, limit: 15)
            let pref = dependencies.geminiConfigStore.defaultEnginePreference
            var loaded: [Int64: (text: String, source: TranslationEngineSource)] = [:]
            for ex in examples {
                if let hit = await dependencies.translationRouter.cachedExampleTranslation(jpText: ex.jpText, preference: pref) {
                    loaded[ex.id] = hit
                } else if pref != .auto,
                          let autoHit = await dependencies.translationRouter.cachedExampleTranslation(jpText: ex.jpText, preference: .auto) {
                    loaded[ex.id] = autoHit
                }
            }
            translatedExamples = loaded
        } catch {
            examples = []
        }
    }

    private func translateExampleSentence(_ ex: ExampleSentence) async -> Bool {
        exampleTranslationError = nil
        translatingExampleIDs.insert(ex.id)
        let pref = dependencies.geminiConfigStore.defaultEnginePreference
        let outcome = await dependencies.translationRouter.translateExampleSentence(
            jpText: ex.jpText,
            englishText: ex.viText,
            preference: pref
        )
        switch outcome {
        case .resolved(let text, let source):
            translatedExamples[ex.id] = (text, source)
            toggledOriginalExampleIDs.remove(ex.id)
            translatingExampleIDs.remove(ex.id)
            return true
        case .requiresOfflineBridge:
            #if canImport(Translation)
            if #available(iOS 18.0, macOS 15.0, *) {
                offlineExampleTarget = ex
                offlineExampleTrigger &+= 1
                return false
            }
            #endif
            translatingExampleIDs.remove(ex.id)
            dependencies.islandToastManager.show("Cần kết nối mạng để dịch mục này", icon: "wifi.slash", accent: .warning)
            return true
        case .failed(let reason, _):
            translatingExampleIDs.remove(ex.id)
            exampleTranslationError = reason
            return true
        }
    }

    private func recordOfflineExampleTranslation(_ rawOutput: String, for ex: ExampleSentence) async {
        let output = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !output.isEmpty {
            let pref = dependencies.geminiConfigStore.defaultEnginePreference
            await dependencies.translationRouter.recordOfflineExampleTranslation(output, jpText: ex.jpText, preference: pref)
            translatedExamples[ex.id] = (output, .appleOffline)
            toggledOriginalExampleIDs.remove(ex.id)
        }
        translatingExampleIDs.remove(ex.id)
    }

    private func translateAllEnglishExamples() async {
        let targets = untranslatedEnglishExamples
        guard !targets.isEmpty else { return }
        isTranslatingAllExamples = true
        exampleTranslationError = nil
        defer { isTranslatingAllExamples = false }
        for ex in targets {
            _ = await translateExampleSentence(ex)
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
    nonisolated(unsafe) let configuration: TranslationSession.Configuration?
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
