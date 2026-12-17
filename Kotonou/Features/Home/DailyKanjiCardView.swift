import SwiftUI

/// Calm, deterministic "Kanji hôm nay" hero card backed by `DailyKanjiStore`.
/// Features streak pill, hint button (stroke count + radical), `Đọc nghĩa` / `Âm đọc` toggle,
/// balanced 2×2 tactile answer grid, Core Text example reveal, and direct Writing Studio entry.
public struct DailyKanjiCardView: View {
    public let targetLevel: Int
    public let preferredLiterals: [String]
    public let onSelectKanji: (KanjiEntry) -> Void
    public let onOpenWritingPractice: (KanjiEntry) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showHint = false
    @State private var wrongShakeOffset: CGFloat = 0

    public init(
        targetLevel: Int,
        preferredLiterals: [String],
        onSelectKanji: @escaping (KanjiEntry) -> Void,
        onOpenWritingPractice: @escaping (KanjiEntry) -> Void
    ) {
        self.targetLevel = targetLevel
        self.preferredLiterals = preferredLiterals
        self.onSelectKanji = onSelectKanji
        self.onOpenWritingPractice = onOpenWritingPractice
    }

    private var store: DailyKanjiStore {
        dependencies.dailyKanjiStore
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow

            if let kanji = store.activeKanji {
                kanjiHeroRow(kanji)

                if showHint {
                    hintPillRow(kanji)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if store.activeIsAnswered {
                    postCompletionSection(kanji)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    answerGrid(kanji)
                }
            } else if store.isLoading {
                ProgressView("Đang chọn Kanji hôm nay...")
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 28)
            }
        }
        .padding(16)
        .nintendoCard(cornerRadius: 20)
        .task(id: targetLevel) {
            guard let db = dependencies.database else { return }
            await store.loadOrRefreshToday(
                database: db,
                targetLevel: targetLevel,
                preferredLiterals: preferredLiterals
            )
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.max.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.jlptColor(for: 3))

            Text(store.isBonusMode ? "Luyện thêm" : "Kanji hôm nay")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.inkPrimary)

            HStack(spacing: 3) {
                Text("🔥")
                    .font(.caption2)
                Text("\(store.streakCount) ngày")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
            }
            .foregroundStyle(KotoTheme.hanVietAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(KotoTheme.hanVietSoftSurface, in: Capsule())

            Spacer(minLength: 4)

            if store.isBonusMode {
                Button {
                    HapticService.selection()
                    showHint = false
                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                        store.returnToToday()
                    }
                } label: {
                    Text("Về hôm nay")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text(store.isDailyCompleted ? "Đã hoàn thành" : "Chưa làm")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(store.isDailyCompleted ? KotoTheme.jlptColor(for: 5) : KotoTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        store.isDailyCompleted
                            ? KotoTheme.jlptColor(for: 5).opacity(0.14)
                            : KotoTheme.editorialSubtleSurface,
                        in: Capsule()
                    )
            }
        }
    }

    // MARK: - Kanji Hero & Controls

    private func kanjiHeroRow(_ kanji: KanjiEntry) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Button {
                HapticService.selection()
                onSelectKanji(kanji)
            } label: {
                Text(kanji.literal)
                    .font(KotoTheme.minchoFont(size: 56, weight: .bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .frame(width: 82, height: 82)
                    .background(KotoTheme.calligraphyPaper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
                    )
            }
            .buttonStyle(.tactile)
            .accessibilityLabel("Mở chi tiết chữ \(kanji.literal)")

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let jlpt = kanji.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }

                    Text(store.state.mode == .meaning ? "Chọn nghĩa & Hán-Việt" : "Chọn âm đọc đúng")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                HStack(spacing: 8) {
                    if !store.activeIsAnswered {
                        Picker("Chế độ", selection: Binding(
                            get: { store.state.mode },
                            set: { newMode in
                                HapticService.selection()
                                Task { await store.setMode(newMode) }
                            }
                        )) {
                            ForEach(DailyKanjiQuizMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 175)

                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? nil : Motion.snappy) {
                                showHint.toggle()
                            }
                        } label: {
                            Image(systemName: showHint ? "lightbulb.fill" : "lightbulb")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(showHint ? KotoTheme.jlptColor(for: 3) : KotoTheme.inkSecondary)
                                .frame(width: 30, height: 30)
                                .liquidGlassCircle(
                                    tint: showHint ? KotoTheme.jlptColor(for: 3).opacity(0.18) : nil,
                                    interactive: true
                                )
                        }
                        .buttonStyle(.tactile)
                        .accessibilityLabel("Gợi ý bộ thủ và số nét")
                    } else if !kanji.hanViet.isEmpty {
                        HanVietBadge(kanji.hanViet, prominent: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .offset(x: wrongShakeOffset)
    }

    private func hintPillRow(_ kanji: KanjiEntry) -> some View {
        HStack(spacing: 8) {
            Label("\(kanji.strokeCount) nét", systemImage: "pencil.line")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(KotoTheme.inkSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(KotoTheme.editorialSubtleSurface, in: Capsule())

            if let radical = kanji.radicalChar ?? kanji.radicalNumber.map({ "Bộ #\($0)" }) {
                Label("Bộ thủ: \(radical)", systemImage: "square.grid.2x2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(KotoTheme.aizomeSoftSurface, in: Capsule())
            }
        }
    }

    // MARK: - 2×2 Answer Grid

    private func answerGrid(_ kanji: KanjiEntry) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(store.activeOptions) { option in
                Button {
                    handleAnswer(optionID: option.id)
                } label: {
                    Text(option.label)
                        .font(.caption.weight(.bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.nintendoKeycap(
                    color: KotoTheme.editorialSubtleSurface,
                    foreground: KotoTheme.inkPrimary,
                    cornerRadius: 12
                ))
            }
        }
    }

    // MARK: - Post-Completion Summary & Actions

    private func postCompletionSection(_ kanji: KanjiEntry) -> some View {
        let isCorrect = store.activeIsCorrect
        let chosenLabel = store.activeOptions.first(where: { $0.id == store.activeSelectedOptionID })?.label

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isCorrect ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isCorrect ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)

                Text(isCorrect ? "Chính xác! Đã ghi nhận hôm nay." : "Đáp án đúng đã được lưu để bạn ôn lại.")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isCorrect ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isCorrect ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent).opacity(0.11),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )

            if !isCorrect, let chosenLabel {
                Text("Bạn đã chọn: \(chosenLabel)")
                    .font(.caption2)
                    .foregroundStyle(KotoTheme.inkTertiary)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if !kanji.onyomi.isEmpty {
                        Text("On: \(kanji.onyomi.prefix(2).joined(separator: "・"))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    if !kanji.kunyomi.isEmpty {
                        Text("Kun: \(kanji.kunyomi.prefix(2).joined(separator: "・"))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }

                Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let example = store.activeExample {
                VStack(alignment: .leading, spacing: 3) {
                    FuriganaText(
                        surface: example.jpText,
                        reading: SentenceTokenizerService.offlineHiraganaReading(for: example.jpText),
                        baseFont: .subheadline.weight(.medium),
                        rubyColor: KotoTheme.inkSecondary,
                        textColor: KotoTheme.inkPrimary,
                        baseFontSize: 14.5,
                        baseFontWeight: .medium
                    )
                    Text(VocabEntry.stripEnglishMarker(example.viText))
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.editorialSubtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    HapticService.selection()
                    onSelectKanji(kanji)
                } label: {
                    Label("Xem chi tiết", systemImage: "book.closed")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.tactile)

                if !kanji.strokePaths.isEmpty {
                    Button {
                        HapticService.selection()
                        onOpenWritingPractice(kanji)
                    } label: {
                        Label("Luyện viết", systemImage: "pencil.and.outline")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(KotoTheme.hanVietSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.tactile)
                }

                Button {
                    HapticService.impact(.light)
                    showHint = false
                    Task {
                        await store.startBonusRound(database: dependencies.database, targetLevel: targetLevel)
                    }
                } label: {
                    Label("Luyện thêm", systemImage: "sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white, cornerRadius: 10))
            }
        }
    }

    private func handleAnswer(optionID: Int) {
        let willBeCorrect = (optionID == store.activeCorrectOptionID)
        showHint = false
        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
            store.submitAnswer(optionID: optionID)
        }
        if willBeCorrect {
            HapticService.notification(.success)
        } else {
            HapticService.notification(.error)
            if !reduceMotion {
                withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = -6 }
                Task {
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = 6 }
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = 0 }
                }
            }
        }
    }
}
