import SwiftData
import SwiftUI
import UserNotifications

#if !SWIFT_PACKAGE
@main
#endif
public struct KotonouApp: App {
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.light.rawValue
    @State private var dependencies = AppDependencies()
    @State private var notificationDelegate: StudyNotificationDelegate?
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
                    installNotificationDelegateIfNeeded()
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

    private func sanitizedDeepLinkSegment(from url: URL, maxLength: Int) -> String? {
        let segments = url.pathComponents.filter { $0 != "/" }
        guard segments.count == 1 else { return nil }
        let raw = segments[0]
        let decoded = raw.removingPercentEncoding ?? raw
        let scalars = decoded.unicodeScalars.filter { scalar in
            scalar.value != 0 && !CharacterSet.controlCharacters.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= maxLength else { return nil }
        return cleaned
    }

    private func handleDeepLink(_ url: URL) {
        if let studyPin = StudyPinDeepLink.parse(url) {
            dependencies.pendingStudyPinDeepLink = studyPin
            return
        }
        guard url.scheme?.lowercased() == "kotonou" else { return }
        let host = url.host?.lowercased() ?? ""

        if host == "review" {
            guard url.pathComponents.filter({ $0 != "/" }).isEmpty else { return }
            dependencies.requestedReviewTrigger += 1
            return
        }

        if host == "handwriting" {
            guard url.pathComponents.filter({ $0 != "/" }).isEmpty else { return }
            dependencies.requestedHandwritingTrigger += 1
            return
        }

        if host == "search" {
            guard let decoded = sanitizedDeepLinkSegment(from: url, maxLength: 200) else { return }
            dependencies.requestedSearchQuery = decoded
            return
        }

        if host == "vocab" {
            guard let decoded = sanitizedDeepLinkSegment(from: url, maxLength: 128),
                  let db = dependencies.database else { return }
            Task {
                if let vocab = try? await db.searchVocab(query: decoded, limit: 1).first {
                    dependencies.pendingSelection = .vocab(vocab)
                }
            }
            return
        }

        if host == "kanji" {
            guard let decoded = sanitizedDeepLinkSegment(from: url, maxLength: 8),
                  let db = dependencies.database else { return }
            Task {
                if let kanji = try? await db.searchKanji(query: decoded, limit: 1).first {
                    dependencies.pendingSelection = .kanji(kanji)
                }
            }
        }
    }

    private func installNotificationDelegateIfNeeded() {
        guard notificationDelegate == nil else { return }
        let deps = dependencies
        let delegate = StudyNotificationDelegate { link in
            deps.pendingNotificationDeepLink = link
        }
        self.notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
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
