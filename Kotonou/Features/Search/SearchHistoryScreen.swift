import SwiftUI

/// Dedicated full-screen Search History destination pushed onto `NavigationStack` (iOS)
/// or presented cleanly inside the macOS search column so the main Search canvas stays ultra-lightweight.
public struct SearchHistoryScreen: View {
    public let onOpenHistoryEntry: (SearchHistoryEntry) -> Void
    public let onSearchHistoryQuery: (String) -> Void
    public let onClearHistory: () -> Void
    public var onDismissMac: (() -> Void)? = nil

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss

    public init(
        onOpenHistoryEntry: @escaping (SearchHistoryEntry) -> Void,
        onSearchHistoryQuery: @escaping (String) -> Void,
        onClearHistory: @escaping () -> Void,
        onDismissMac: (() -> Void)? = nil
    ) {
        self.onOpenHistoryEntry = onOpenHistoryEntry
        self.onSearchHistoryQuery = onSearchHistoryQuery
        self.onClearHistory = onClearHistory
        self.onDismissMac = onDismissMac
    }

    public var body: some View {
        let store = dependencies.searchHistoryStore

        VStack(spacing: 0) {
            #if os(macOS)
            if let onDismissMac {
                HStack(spacing: 8) {
                    Button {
                        onDismissMac()
                    } label: {
                        Label("Tra cứu", systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(KotoTheme.aizomeIndigo)

                    Spacer()

                    Text("Lịch sử tra cứu")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.inkPrimary)

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(KotoTheme.editorialCanvas)

                Divider().overlay(KotoTheme.editorialSeparator)
            }
            #endif

            if store.entries.isEmpty {
                ContentUnavailableView(
                    "Chưa có lịch sử tra cứu",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Các từ vựng, Hán tự và ngữ pháp bạn mở sẽ được lưu theo ngày tại đây.")
                )
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SearchHistorySectionView(
                    store: store,
                    showsTitleHeader: false,
                    onOpenHistoryEntry: { entry in
                        onOpenHistoryEntry(entry)
                    },
                    onSearchHistoryQuery: { query in
                        onSearchHistoryQuery(query)
                        #if os(macOS)
                        onDismissMac?()
                        #else
                        dismiss()
                        #endif
                    },
                    onClearHistory: onClearHistory
                )
            }
        }
        .background(AmbientCanvasView())
        .navigationTitle("Lịch sử tra cứu")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
