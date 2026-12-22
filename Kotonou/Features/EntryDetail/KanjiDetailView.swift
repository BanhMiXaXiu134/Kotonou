import SwiftUI

public struct KanjiDetailView: View {
    public let entry: KanjiEntry
    public var showsInlineSideContent: Bool = true
    public var onSelectVocab: ((VocabEntry) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var compoundWords: [VocabEntry] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0
    @State private var addMeaningTrigger = 0
    @State private var isShowingTracingDojo = false

    public init(
        entry: KanjiEntry,
        showsInlineSideContent: Bool = true,
        onSelectVocab: ((VocabEntry) -> Void)? = nil
    ) {
        self.entry = entry
        self.showsInlineSideContent = showsInlineSideContent
        self.onSelectVocab = onSelectVocab
    }

    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                heroHeaderSection

                Divider().overlay(KotoTheme.editorialSeparator)

                readingsSection

                Divider().overlay(KotoTheme.editorialSeparator)

                CommunityMeaningsSection(
                    entryKey: "kanji:\(entry.literal)",
                    headword: entry.literal,
                    externalAddTrigger: addMeaningTrigger
                )

                if showsInlineSideContent {
                    Divider().overlay(KotoTheme.editorialSeparator)
                    compoundsSection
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
        .sheet(isPresented: $isShowingTracingDojo) {
            KanjiWritingPracticeView(entry: entry)
        }
        .safeAreaInset(edge: .bottom) {
            floatingActionBar
        }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: actionFeedbackTrigger)
        #endif
        .navigationTitle(entry.literal)
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let isPinned = dependencies.studyPinManager.isPinned(kind: .kanji, entryID: String(entry.id))
                Button {
                    HapticService.selection()
                    Task {
                        let outcome = await dependencies.studyPinManager.togglePin(
                            kind: .kanji,
                            entryID: String(entry.id),
                            term: entry.literal,
                            reading: (entry.onyomi + entry.kunyomi).prefix(2).joined(separator: "・"),
                            meaningVi: VocabEntry.stripEnglishMarker(entry.meaningVi)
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
            dependencies.searchHistoryStore.recordSelection(.kanji(entry))
            await loadCompoundWords()
        }
    }

    // MARK: - Single Calligraphy Grid + Hán-Việt Seal (Seigaiha Backdrop)

    @ViewBuilder
    private var heroHeaderSection: some View {
        ZStack(alignment: .topTrailing) {
            Text(entry.literal)
                .font(KotoTheme.minchoFont(size: 160, weight: .bold))
                .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.045))
                .offset(x: 10, y: -22)
                .allowsHitTesting(false)

            if isCompactWidth {
                VStack(alignment: .center, spacing: 14) {
                    calligraphyBox
                    kanjiIdentitySummary
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    calligraphyBox
                    kanjiIdentitySummary
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background {
            SeigaihaPatternView(opacity: 0.04)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var calligraphyBox: some View {
        if !entry.strokePaths.isEmpty {
            KanjiStrokeAnimationView(strokePaths: entry.strokePaths, size: 156)
        } else {
            Text(entry.literal)
                .font(KotoTheme.minchoFont(size: 72, weight: .semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(width: 156, height: 156)
                .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.0)
                )
        }
    }

    private var kanjiIdentitySummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Text(entry.literal)
                    .font(KotoTheme.minchoFont(size: 56, weight: .bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .lineLimit(1)

                VStack(alignment: .leading, spacing: 5) {
                    if !entry.hanViet.isEmpty {
                        HanVietBadge(entry.hanViet, prominent: true, tilted: true)
                    }

                    if !entry.alternateHanVietReadings.isEmpty {
                        Text("âm khác: \(entry.alternateHanVietReadings.joined(separator: ", ").lowercased())")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }

                Spacer(minLength: 4)

                Text("漢\n字")
                    .font(KotoTheme.minchoFont(size: 10, weight: .bold))
                    .lineSpacing(2)
                    .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.45))
                    .padding(.vertical, 5)
                    .padding(.horizontal, 4)
                    .background(KotoTheme.aizomeSoftSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if !entry.meaningVi.isEmpty {
                Text(VocabEntry.stripEnglishMarker(entry.meaningVi))
                    .font(.body.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if let jlpt = entry.jlptLabel {
                    JLPTBadge(label: jlpt)
                }
                inlinePill(label: "Bộ thủ", value: entry.radicalChar ?? entry.radicalNumber.map { "#\($0)" } ?? "—")
                inlinePill(label: "Số nét", value: "\(entry.strokeCount)")
                if let freq = entry.frequencyRank {
                    inlinePill(label: "Tần suất", value: "#\(freq)")
                }
                if let grade = entry.grade {
                    inlinePill(label: "Cấp học", value: "Lớp \(grade)")
                }
                if !entry.strokePaths.isEmpty {
                    Button {
                        HapticService.selection()
                        isShowingTracingDojo = true
                    } label: {
                        Label("Luyện viết", systemImage: "pencil.and.outline")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.nintendoKeycap(
                        color: KotoTheme.hanVietAccent,
                        foreground: .white,
                        cornerRadius: 10
                    ))
                }
            }
        }
    }

    private func inlinePill(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(KotoTheme.inkSecondary)
            Text(value)
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(KotoTheme.inkPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(KotoTheme.editorialSubtleSurface, in: Capsule())
    }

    // MARK: - Onyomi & Kunyomi Readings

    private var readingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader("Cách đọc On / Kun", systemImage: "character.book.closed")

            if !entry.onyomi.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Âm On (Onyomi)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                    FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(entry.onyomi, id: \.self) { reading in
                            KanjiReadingChip(reading: reading, isOnyomi: true)
                        }
                    }
                }
            }

            if !entry.kunyomi.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Âm Kun (Kunyomi)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                    FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(entry.kunyomi, id: \.self) { reading in
                            KanjiReadingChip(reading: reading, isOnyomi: false)
                        }
                    }
                }
            }

            if entry.onyomi.isEmpty && entry.kunyomi.isEmpty {
                Text("Chưa có thông tin âm On/Kun.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }
        }
    }

    // MARK: - Compound Words

    private var compoundsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader("Từ ghép phổ biến", systemImage: "square.stack.3d.up", trailingText: "\(compoundWords.count)")

            if compoundWords.isEmpty {
                Text("Chưa có từ ghép liên kết.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(compoundWords.enumerated()), id: \.element.id) { idx, vocab in
                        Button {
                            actionFeedbackTrigger += 1
                            HapticService.selection()
                            onSelectVocab?(vocab)
                        } label: {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(vocab.headword)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(KotoTheme.inkPrimary)
                                        if vocab.headword != vocab.reading {
                                            Text(vocab.reading)
                                                .font(.caption)
                                                .foregroundStyle(KotoTheme.inkSecondary)
                                        }
                                        if !vocab.hanViet.isEmpty {
                                            HanVietBadge(vocab.hanViet)
                                        }
                                    }
                                    Text(vocab.cleanPrimaryGlossVi)
                                        .font(.caption)
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let jlpt = vocab.jlptLabel {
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

                        if idx < compoundWords.count - 1 {
                            Divider().overlay(KotoTheme.editorialSeparator)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Pure Floating Liquid Glass Action Pill Bar

    private var floatingActionBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 4) {
                KanjiAudioPillButton(entry: entry)
                    .help("Nghe phát âm (⌘P)")

                Divider()
                    .frame(height: 18)

                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    ClipboardHelper.copy(entry.literal)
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
                        entryType: .kanji,
                        entryID: entry.id,
                        headword: entry.literal,
                        reading: (entry.onyomi + entry.kunyomi).prefix(4).joined(separator: ", "),
                        hanViet: entry.hanViet,
                        meaningSummary: VocabEntry.stripEnglishMarker(entry.meaningVi)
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

    private func loadCompoundWords() async {
        guard let db = dependencies.database else { return }
        do {
            compoundWords = try await db.fetchCompoundWords(forKanji: entry.literal, limit: 25)
        } catch {
            compoundWords = []
        }
    }
}

private struct KanjiReadingChip: View {
    let reading: String
    let isOnyomi: Bool
    @Environment(SpeechService.self) private var speechService

    var body: some View {
        Button {
            HapticService.selection()
            speechService.speak(reading)
        } label: {
            Text(reading)
                .font(.subheadline.weight(isOnyomi ? .semibold : .medium))
                .foregroundStyle(isOnyomi ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isOnyomi ? KotoTheme.aizomeSoftSurface : KotoTheme.editorialSubtleSurface, in: Capsule())
        }
        .buttonStyle(.tactile)
    }
}

private struct KanjiAudioPillButton: View {
    let entry: KanjiEntry
    @Environment(SpeechService.self) private var speechService

    private var isSpeakingCurrent: Bool {
        let target = entry.onyomi.first ?? entry.kunyomi.first ?? entry.literal
        return speechService.isSpeaking(target)
    }

    var body: some View {
        Button {
            HapticService.impact(.light)
            speechService.speakKanji(entry)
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
