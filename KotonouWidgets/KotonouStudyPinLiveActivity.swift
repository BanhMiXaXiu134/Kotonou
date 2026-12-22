#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

/// Dynamic Island & Lock Screen Study Pin Live Activity for **Kotonou (言能)**.
public struct KotonouStudyPinLiveActivity: Widget {
    public init() {}

    private static let indigoAccent = Color(red: 0.180, green: 0.565, blue: 0.980)

    public var body: some WidgetConfiguration {
        ActivityConfiguration(for: KotonouStudyPinAttributes.self) { context in
            lockScreenBanner(state: context.state)
                .widgetURL(context.state.deepLinkURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.categoryLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(state.term)
                            .font(.custom("Hiragino Mincho ProN", size: 20).weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if !state.reading.isEmpty && state.reading != state.term {
                        Text(state.reading)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.indigoAccent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.trailing, 4)
                    } else {
                        Text("言能")
                            .font(.custom("Hiragino Mincho ProN", size: 12).weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 4)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack(alignment: .bottom, spacing: 8) {
                        Text(state.meaningVi)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text("Mở →")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Self.indigoAccent)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Text(state.term)
                    .font(.custom("Hiragino Mincho ProN", size: 14).weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } compactTrailing: {
                if !state.reading.isEmpty && state.reading != state.term {
                    Text(state.reading)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Self.indigoAccent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.70)
                } else {
                    Text("言能")
                        .font(.custom("Hiragino Mincho ProN", size: 11).weight(.bold))
                        .foregroundStyle(Self.indigoAccent)
                }
            } minimal: {
                Text(state.term.first.map(String.init) ?? "言")
                    .font(.custom("Hiragino Mincho ProN", size: 14).weight(.bold))
                    .foregroundStyle(Self.indigoAccent)
            }
            .widgetURL(state.deepLinkURL)
        }
    }

    @ViewBuilder
    private func lockScreenBanner(state: KotonouStudyPinContentState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(state.term)
                    .font(.custom("Hiragino Mincho ProN", size: 24).weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if !state.reading.isEmpty && state.reading != state.term {
                    Text(state.reading)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Self.indigoAccent)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(state.categoryLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }

            HStack(alignment: .bottom, spacing: 8) {
                Text(state.meaningVi)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text("Mở →")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Self.indigoAccent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .activityBackgroundTint(Color(UIColor.secondarySystemBackground))
        .activitySystemActionForegroundColor(Self.indigoAccent)
    }
}
#endif
