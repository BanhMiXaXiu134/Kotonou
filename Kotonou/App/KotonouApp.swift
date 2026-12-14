import SwiftData
import SwiftUI

#if !SWIFT_PACKAGE
@main
#endif
public struct KotonouApp: App {
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.light.rawValue
    @State private var dependencies = AppDependencies()
    @State private var focusSearchTrigger = 0
    private let modelContainer: ModelContainer

    private var preferredColorScheme: ColorScheme? {
        (AppAppearance(rawValue: appAppearanceRaw) ?? .light).colorScheme
    }

    public init() {
        UserDataStore.migrateLegacyDataIfNeeded()
        do {
            self.modelContainer = try UserDataStore.makeContainer(inMemory: false, enableCloudKit: false)
        } catch {
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }
    }

    public var body: some Scene {
        WindowGroup("Kotonou", id: "main") {
            RootView(focusSearchTrigger: focusSearchTrigger)
                .environment(dependencies)
                .environment(dependencies.speechService)
                .modelContainer(modelContainer)
                .preferredColorScheme(preferredColorScheme)
                .task {
                    consumeLaunchURLArgumentIfNeeded()
                }
                .onOpenURL { url in
                    handleDeepLink(url)
                }
        }
        #if os(macOS)
        .commands {
            CommandMenu("Tra cứu") {
                Button("Tìm kiếm nhanh") {
                    focusSearchTrigger += 1
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Tất cả") {
                    dependencies.requestedTab = .all
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Từ vựng") {
                    dependencies.requestedTab = .vocab
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Hán tự") {
                    dependencies.requestedTab = .kanji
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Ngữ pháp") {
                    dependencies.requestedTab = .grammar
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("Ví dụ") {
                    dependencies.requestedTab = .examples
                }
                .keyboardShortcut("5", modifiers: .command)

                Divider()

                Button("Phát âm mục đang chọn") {
                    dependencies.playAudioTrigger += 1
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Lưu / Bỏ lưu sổ tay") {
                    dependencies.toggleBookmarkTrigger += 1
                }
                .keyboardShortcut("b", modifiers: .command)
            }
        }
        #endif

        #if os(macOS)
        MenuBarExtra("Kotonou", systemImage: "character.book.closed") {
            MacMenuBarLookupView()
                .environment(dependencies)
                .environment(dependencies.speechService)
                .modelContainer(modelContainer)
                .preferredColorScheme(preferredColorScheme)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(dependencies)
                .environment(dependencies.speechService)
                .modelContainer(modelContainer)
                .preferredColorScheme(preferredColorScheme)
        }
        #endif
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "kotonou" else { return }
        let host = url.host?.lowercased() ?? ""

        if host == "review" {
            dependencies.requestedReviewTrigger += 1
            return
        }

        if host == "handwriting" {
            dependencies.requestedHandwritingTrigger += 1
            return
        }

        if host == "search" {
            let rawQuery = url.pathComponents.dropFirst().first ?? ""
            let decoded = rawQuery.removingPercentEncoding ?? rawQuery
            dependencies.requestedSearchQuery = decoded
            return
        }

        if host == "vocab" {
            let rawWord = url.pathComponents.dropFirst().first ?? ""
            let decoded = rawWord.removingPercentEncoding ?? rawWord
            guard !decoded.isEmpty, let db = dependencies.database else { return }
            Task {
                if let vocab = try? await db.searchVocab(query: decoded, limit: 1).first {
                    dependencies.pendingSelection = .vocab(vocab)
                }
            }
            return
        }

        if host == "kanji" {
            let rawLiteral = url.pathComponents.dropFirst().first ?? ""
            let decoded = rawLiteral.removingPercentEncoding ?? rawLiteral
            guard !decoded.isEmpty, let db = dependencies.database else { return }
            Task {
                if let kanji = try? await db.searchKanji(query: decoded, limit: 1).first {
                    dependencies.pendingSelection = .kanji(kanji)
                }
            }
        }
    }

    private func consumeLaunchURLArgumentIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-openURL"),
              idx + 1 < args.count,
              let url = URL(string: args[idx + 1]) else {
            return
        }
        handleDeepLink(url)
    }
}
