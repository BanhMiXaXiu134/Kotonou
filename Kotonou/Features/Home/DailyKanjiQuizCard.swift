import SwiftUI

/// Compact "Thử thách Hán tự hôm nay" Nintendo card right on `HomeDashboardView`
/// featuring 4 pushable keycap options, Jade Green / Switch Red shake feedback,
/// 1-tap "Xem chi tiết", "Làm thêm" replay, and automatic daily stamp completion.
public struct DailyKanjiQuizCard: View {
    public let targetJLPTLevel: Int
    public let preferredKanjiLiterals: [String]
    public let onSelectKanji: (KanjiEntry) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var questions: [DailyKanjiQuizQuestion] = []
    @State private var currentIndex = 0
    @State private var selectedOption: Int?
    @State private var correctCount = 0
    @State private var roundOffset = 0
    @State private var isCompleted = false
    @State private var wrongShakeOffset: CGFloat = 0

    public init(
        targetJLPTLevel: Int,
        preferredKanjiLiterals: [String],
        onSelectKanji: @escaping (KanjiEntry) -> Void
    ) {
        self.targetJLPTLevel = targetJLPTLevel
        self.preferredKanjiLiterals = preferredKanjiLiterals
        self.onSelectKanji = onSelectKanji
    }

    public var body: some View {
        if !questions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KotoTheme.hanVietAccent)
                    Text("THỬ THÁCH HÁN TỰ HÔM NAY")
                        .font(.caption.weight(.heavy))
                        .tracking(0.8)
                        .foregroundStyle(KotoTheme.inkSecondary)

                    Spacer()

                    if !isCompleted {
                        Text("\(currentIndex + 1)/\(questions.count)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .contentTransition(.numericText())
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }
                }

                if isCompleted {
                    completedStateView
                } else if currentIndex < questions.count {
                    activeQuestionView(questions[currentIndex])
                }
            }
            .padding(16)
            .nintendoCard(cornerRadius: 20)
            .task(id: "\(targetJLPTLevel)-\(roundOffset)") {
                await loadQuestions()
            }
        } else {
            Color.clear
                .frame(height: 0)
                .task(id: "\(targetJLPTLevel)-\(roundOffset)") {
                    await loadQuestions()
                }
        }
    }

    @ViewBuilder
    private func activeQuestionView(_ question: DailyKanjiQuizQuestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text(question.entry.literal)
                    .font(KotoTheme.minchoFont(size: 52, weight: .bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .frame(width: 72, height: 72)
                    .background(KotoTheme.calligraphyPaper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    if let jlpt = question.entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                    Text(question.promptSubtitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                    Button {
                        HapticService.selection()
                        onSelectKanji(question.entry)
                    } label: {
                        Label("Xem chi tiết", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .offset(x: wrongShakeOffset)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { idx, title in
                    let isChosen = selectedOption == idx
                    let isCorrect = idx == question.correctIndex
                    let reveal = selectedOption != nil
                    let bgColor: Color = {
                        if reveal && isCorrect { return KotoTheme.jlptColor(for: 5) } // Jade
                        if reveal && isChosen && !isCorrect { return KotoTheme.hanVietAccent } // Switch Red
                        return KotoTheme.editorialSubtleSurface
                    }()
                    let fgColor: Color = (reveal && (isCorrect || isChosen)) ? .white : KotoTheme.inkPrimary

                    Button {
                        handleAnswerTap(idx, question: question)
                    } label: {
                        Text(title)
                            .font(.caption.weight(.bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.nintendoKeycap(color: bgColor, foreground: fgColor, cornerRadius: 12))
                    .disabled(selectedOption != nil)
                }
            }
        }
    }

    private var completedStateView: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(KotoTheme.hanVietAccent)
                    .frame(width: 48, height: 48)
                Text("済")
                    .font(KotoTheme.minchoFont(size: 24, weight: .bold))
                    .foregroundStyle(.white)
            }
            .rotationEffect(.degrees(-4))

            VStack(alignment: .leading, spacing: 3) {
                Text("Hoàn thành! Đúng \(correctCount)/\(questions.count) câu")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                Text("Đã đóng dấu Hán tự hôm nay vào sổ chuyên cần.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }

            Spacer()

            Button {
                HapticService.impact(.light)
                roundOffset += 1
            } label: {
                Text("Làm thêm")
                    .font(.caption.weight(.heavy))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white, cornerRadius: 11))
        }
    }

    private func handleAnswerTap(_ index: Int, question: DailyKanjiQuizQuestion) {
        guard selectedOption == nil else { return }
        selectedOption = index
        let isRight = index == question.correctIndex
        if isRight {
            correctCount += 1
            HapticService.notification(.success)
        } else {
            HapticService.notification(.error)
            if !reduceMotion {
                withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = -7 }
                Task {
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = 7 }
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.linear(duration: 0.06)) { wrongShakeOffset = 0 }
                }
            }
        }

        Task {
            try? await Task.sleep(for: .milliseconds(850))
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                selectedOption = nil
                if currentIndex + 1 < questions.count {
                    currentIndex += 1
                } else {
                    isCompleted = true
                    StudyStampStore.shared.recordStudyToday()
                }
            }
        }
    }

    private func loadQuestions() async {
        guard let db = dependencies.database else { return }
        let pool = (try? await db.fetchKanjiForQuiz(
            targetJLPT: targetJLPTLevel,
            preferredLiterals: preferredKanjiLiterals,
            limit: 80
        )) ?? []
        let generated = DailyKanjiQuizGenerator.generate(
            from: pool,
            questionCount: 4,
            date: Date(),
            roundOffset: roundOffset
        )
        questions = generated
        currentIndex = 0
        selectedOption = nil
        correctCount = 0
        isCompleted = false
    }
}
