import SwiftUI

public struct KanjiDetailView: View {
    public let entry: KanjiEntry
    public var showsInlineSideContent: Bool = true
    public var onSelectVocab: ((VocabEntry) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var compoundWords: [VocabEntry] = []
    @State private var didCopy = false
    @State private var actionFeedbackTrigger = 0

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

    private var isSpeakingCurrent: Bool {
        let target = entry.onyomi.first ?? entry.kunyomi.first ?? entry.literal
        return speechService.isSpeaking(target)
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
                    headword: entry.literal
                )

                if showsInlineSideContent {
                    Divider().overlay(KotoTheme.editorialSeparator)
                    compoundsSection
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
        .background(LiquidGlassBackdrop())
        .safeAreaInset(edge: .bottom) {
            floatingActionBar
        }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: actionFeedbackTrigger)
        #endif
        .navigationTitle(entry.literal)
        .task(id: entry.id) {
            await loadCompoundWords()
        }
    }

    // MARK: - Single Calligraphy Grid + Hán-Việt Seal (Seigaiha Backdrop)

    @ViewBuilder
    private var heroHeaderSection: some View {
        ZStack {
            SeigaihaPatternView(opacity: 0.04)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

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
    }

    @ViewBuilder
    private var calligraphyBox: some View {
        if !entry.strokePaths.isEmpty {
            KanjiStrokeAnimationView(strokePaths: entry.strokePaths, size: 156)
        } else {
            Text(entry.literal)
                .font(.system(size: 72, weight: .semibold))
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
                            Button {
                                actionFeedbackTrigger += 1
                                HapticService.selection()
                                speechService.speak(reading)
                            } label: {
                                Text(reading)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                            }
                            .buttonStyle(.tactile)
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
                            Button {
                                actionFeedbackTrigger += 1
                                HapticService.selection()
                                speechService.speak(reading)
                            } label: {
                                Text(reading)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                            }
                            .buttonStyle(.tactile)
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
                Button {
                    actionFeedbackTrigger += 1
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
                .help("Nghe phát âm (⌘P)")

                Divider()
                    .frame(height: 18)

                Button {
                    actionFeedbackTrigger += 1
                    HapticService.selection()
                    ClipboardHelper.copy(entry.literal)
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
                        entryType: .kanji,
                        entryID: entry.id,
                        headword: entry.literal,
                        reading: (entry.onyomi + entry.kunyomi).prefix(4).joined(separator: ", "),
                        hanViet: entry.hanViet,
                        meaningSummary: VocabEntry.stripEnglishMarker(entry.meaningVi)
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

    private func loadCompoundWords() async {
        guard let db = dependencies.database else { return }
        do {
            compoundWords = try await db.fetchCompoundWords(forKanji: entry.literal, limit: 25)
        } catch {
            compoundWords = []
        }
    }
}
