import SwiftData
import SwiftUI

public struct SRSReviewView: View {
    public var filterEntryKeys: Set<String>? = nil
    public var filterTitle: String? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \SavedItem.nextReviewDate, order: .forward) private var allSavedItems: [SavedItem]
    @Query(sort: \Notebook.createdAt, order: .forward) private var notebooks: [Notebook]

    @AppStorage("showFuriganaByDefault") private var showFuriganaByDefault: Bool = true

    @State private var selectedNotebookID: UUID?
    @State private var includeNotDue = false
    @State private var showFuriganaOnFront = false
    @State private var didInitializeFurigana = false
    @State private var isFlipped = false
    @State private var reviewedCount = 0
    @State private var comboStreak = 0
    @State private var burstTrigger = 0
    @State private var reviewedIDsInSession: Set<UUID> = []

    private let dailyQuestGoal = 10

    public init(filterEntryKeys: Set<String>? = nil, filterTitle: String? = nil) {
        self.filterEntryKeys = filterEntryKeys
        self.filterTitle = filterTitle
    }

    private var candidateItems: [SavedItem] {
        let now = Date()
        return allSavedItems.filter { item in
            if let filterEntryKeys {
                let key = "\(item.entryTypeRaw):\(item.entryID)"
                if !filterEntryKeys.contains(key) {
                    return false
                }
            }
            if let nbID = selectedNotebookID, item.notebook?.id != nbID {
                return false
            }
            if reviewedIDsInSession.contains(item.id) {
                return false
            }
            return includeNotDue || item.isDue(asOf: now)
        }
    }

    private var currentItem: SavedItem? {
        candidateItems.first
    }

    private var questProgress: Double {
        min(1.0, Double(reviewedCount) / Double(dailyQuestGoal))
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 16) {
                filterAndQuestHeader

                Spacer(minLength: 8)

                if allSavedItems.isEmpty {
                    ContentUnavailableView(
                        "Chưa có thẻ ghi nhớ",
                        systemImage: "rectangle.stack",
                        description: Text("Hãy lưu từ vựng, Hán tự hoặc ngữ pháp vào Sổ tay để bắt đầu ôn tập SM-2.")
                    )
                    .padding(24)
                    .liquidGlassCard(cornerRadius: 22)
                    .padding(.horizontal, 24)
                } else if let item = currentItem {
                    FlashcardFlipView(
                        item: item,
                        isFlipped: $isFlipped,
                        showFuriganaOnFront: showFuriganaOnFront
                    )
                    .padding(.horizontal, 16)

                    if isFlipped {
                        ratingBar(for: item)
                    } else {
                        Button {
                            HapticService.impact(.light)
                            withAnimation(reduceMotion ? nil : Motion.fluid) {
                                isFlipped = true
                            }
                        } label: {
                            Text("Hiện đáp án")
                                .font(.headline)
                                .padding(.horizontal, 28)
                                .padding(.vertical, 12)
                                .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.22), interactive: true)
                        }
                        .buttonStyle(.tactile)
                    }
                } else {
                    ZStack {
                        SeigaihaPatternView(opacity: 0.05)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

                        ContentUnavailableView {
                            Label("Hoàn thành xuất sắc!", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(KotoTheme.jlptColor(for: 5))
                        } description: {
                            Text("Bạn đã ôn xong \(reviewedCount) thẻ trong phiên này. Mọi thẻ đến hạn đã được cập nhật lịch SM-2.")
                        } actions: {
                            Button("Ôn thêm thẻ chưa đến hạn") {
                                HapticService.selection()
                                reviewedIDsInSession.removeAll()
                                includeNotDue = true
                                isFlipped = false
                            }
                            .adaptiveGlassButtonStyle(prominent: true)
                        }
                        .padding(24)
                    }
                    .liquidGlassCard(cornerRadius: 22, tint: KotoTheme.jlptColor(for: 5).opacity(0.18))
                    .padding(.horizontal, 24)
                }

                Spacer(minLength: 12)
            }
            .padding(.vertical, 12)

            SakuraBurstView(trigger: burstTrigger)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LiquidGlassBackdrop())
        #if os(iOS)
        .sensoryFeedback(.success, trigger: burstTrigger)
        #endif
        .navigationTitle("Ôn tập SRS")
        .onAppear {
            if !didInitializeFurigana {
                showFuriganaOnFront = showFuriganaByDefault
                didInitializeFurigana = true
            }
        }
    }

    private var filterAndQuestHeader: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 10) {
                Picker("Sổ tay", selection: $selectedNotebookID) {
                    Text("Tất cả sổ tay").tag(UUID?.none)
                    ForEach(notebooks) { notebook in
                        Text(notebook.name).tag(UUID?.some(notebook.id))
                    }
                }
                .labelsHidden()

                Toggle("Furigana", isOn: $showFuriganaOnFront)
                    .toggleStyle(.button)

                Spacer(minLength: 4)

                if comboStreak >= 2 {
                    HStack(spacing: 3) {
                        Image(systemName: "flame.fill")
                            .font(.caption2.bold())
                        Text("\(comboStreak)")
                            .font(.caption.bold().monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(KotoTheme.jlptColor(for: 3))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(KotoTheme.jlptColor(for: 3).opacity(0.15), in: Capsule())
                }

                // Daily Quest Ring
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .stroke(KotoTheme.editorialSeparator, lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: questProgress)
                            .stroke(KotoTheme.aizomeIndigo, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : Motion.fluid, value: questProgress)
                    }
                    .frame(width: 20, height: 20)

                    Text("\(reviewedCount)/\(dailyQuestGoal)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .contentTransition(.numericText())
                        .foregroundStyle(KotoTheme.inkPrimary)
                }

                Text("• Còn \(candidateItems.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .contentTransition(.numericText())
                    .foregroundStyle(KotoTheme.inkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liquidGlassBar(cornerRadius: 14)
            .padding(.horizontal, 16)
        }
    }

    private func ratingBar(for item: SavedItem) -> some View {
        let state = SRSState(
            repetitions: item.repetitions,
            intervalDays: item.intervalDays,
            easeFactor: item.easeFactor
        )

        return AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 10) {
                ForEach(SRSRating.allCases) { rating in
                    let preview = SRSAlgorithm.schedule(state: state, rating: rating)
                    let tint = tintColor(for: rating)
                    Button {
                        submitRating(rating, for: item)
                    } label: {
                        VStack(spacing: 2) {
                            Text(rating.title)
                                .font(.subheadline.weight(.semibold))
                            Text(SRSAlgorithm.formattedIntervalLabel(days: preview.intervalDays))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 96, minHeight: 48)
                        .padding(.horizontal, 8)
                        .liquidGlassCard(cornerRadius: 14, tint: tint, interactive: true)
                    }
                    .buttonStyle(.tactile)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func submitRating(_ rating: SRSRating, for item: SavedItem) {
        switch rating {
        case .again:
            HapticService.notification(.warning)
            comboStreak = 0
        case .hard:
            HapticService.selection()
            comboStreak += 1
        case .good, .easy:
            HapticService.notification(.success)
            comboStreak += 1
            burstTrigger += 1
        }

        let currentState = SRSState(
            repetitions: item.repetitions,
            intervalDays: item.intervalDays,
            easeFactor: item.easeFactor
        )
        let updated = SRSAlgorithm.schedule(state: currentState, rating: rating)
        item.repetitions = updated.repetitions
        item.intervalDays = updated.intervalDays
        item.easeFactor = updated.easeFactor
        item.nextReviewDate = updated.nextReviewDate
        item.lastReviewedAt = Date()

        try? modelContext.save()
        WidgetSummaryStore.syncFromContext(modelContext)

        withAnimation(reduceMotion ? nil : Motion.fluid) {
            isFlipped = false
            reviewedCount += 1
            reviewedIDsInSession.insert(item.id)
        }

        if candidateItems.isEmpty {
            burstTrigger += 1
        }
    }

    private func tintColor(for rating: SRSRating) -> Color {
        switch rating {
        case .again: return KotoTheme.jlptColor(for: 2)
        case .hard: return KotoTheme.jlptColor(for: 3)
        case .good: return KotoTheme.jlptColor(for: 4)
        case .easy: return KotoTheme.jlptColor(for: 5)
        }
    }
}
