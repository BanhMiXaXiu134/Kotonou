import SwiftUI

/// Tactile Mon–Sun Hanko attendance card stamping a Switch Red `済` seal on each active study day.
public struct StudyStampCardView: View {
    public let savedCount: Int
    public var onOpenSavedItems: (() -> Void)? = nil

    @State private var stampStore = StudyStampStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let organicAngles: [Double] = [-5.0, 3.5, -2.5, 4.5, -4.0, 2.5, -3.5]

    public init(
        savedCount: Int = 0,
        onOpenSavedItems: (() -> Void)? = nil
    ) {
        self.savedCount = savedCount
        self.onOpenSavedItems = onOpenSavedItems
    }

    public var body: some View {
        let week = stampStore.currentWeekDays()
        let streak = stampStore.currentStreakDays()

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Text("NHỊP HỌC TUẦN")
                        .font(.caption.weight(.bold))
                        .tracking(0.9)
                        .foregroundStyle(KotoTheme.inkSecondary)

                    if streak > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text("\(streak) ngày")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(KotoTheme.hanVietAccent, in: Capsule())
                    }
                }

                Spacer()

                if let onOpenSavedItems {
                    Button {
                        HapticService.selection()
                        onOpenSavedItems()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bookmark.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text("\(savedCount) đã lưu")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 0) {
                ForEach(Array(week.enumerated()), id: \.element.id) { idx, day in
                    VStack(spacing: 6) {
                        Text(day.weekdayLabel)
                            .font(.system(size: 10, weight: day.isToday ? .bold : .medium, design: .rounded))
                            .foregroundStyle(day.isToday ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)

                        stampSlot(for: day, angle: organicAngles[idx % organicAngles.count])
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(14)
        .nintendoCard(cornerRadius: 20)
    }

    @ViewBuilder
    private func stampSlot(for day: StudyStampDay, angle: Double) -> some View {
        ZStack {
            Circle()
                .fill(day.isToday && !day.isStamped ? KotoTheme.aizomeSoftSurface : KotoTheme.editorialSubtleSurface.opacity(day.isFuture ? 0.45 : 0.95))
                .frame(width: 34, height: 34)
                .overlay(
                    Circle()
                        .strokeBorder(
                            day.isToday ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator,
                            style: StrokeStyle(lineWidth: day.isToday ? 1.5 : 1.0, dash: day.isStamped ? [] : [3, 2.5])
                        )
                )

            if day.isStamped {
                ZStack {
                    Circle()
                        .fill(KotoTheme.hanVietSoftSurface)
                    Circle()
                        .strokeBorder(KotoTheme.hanVietAccent, lineWidth: 1.6)
                    Text("済")
                        .font(KotoTheme.minchoFont(size: 15, weight: .bold))
                        .foregroundStyle(KotoTheme.hanVietAccent)
                }
                .frame(width: 32, height: 32)
                .rotationEffect(.degrees(angle))
                .transition(.scale(scale: 1.4).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : Motion.nintendoSnap, value: stampStore.lastStampedAnimationTick)
    }
}
