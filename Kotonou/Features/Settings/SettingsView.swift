import SwiftData
import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Query(sort: \SavedItem.createdAt, order: .reverse) private var savedItems: [SavedItem]
    @State private var isShowingSavedSheet = false

    public var onSelectSavedEntry: ((DictionarySelection) -> Void)? = nil

    @AppStorage(SpeechService.engineModeKey) private var engineModeRaw: String = TTSEngineMode.neuralCached.rawValue
    @AppStorage(SpeechService.voiceIdentifierKey) private var selectedVoiceID: String = ""
    @AppStorage(SpeechService.speedPresetKey) private var speedPresetRaw: String = SpeechSpeedPreset.natural.rawValue
    @AppStorage("showFuriganaByDefault") private var showFuriganaByDefault: Bool = true
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.light.rawValue
    @AppStorage("targetJLPTLevel") private var targetJLPTLevel: Int = 5
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @AppStorage(KotoSettingsKeys.autoTranslateEnglishEntries) private var autoTranslateEnglishEntries: Bool = false
    @AppStorage(KotoSettingsKeys.handwritingBackendPreference) private var handwritingBackendRaw: String = HandwritingBackendPreference.auto.rawValue
    @AppStorage(KotoSettingsKeys.notificationsEnabled) private var notificationsEnabled: Bool = false
    @AppStorage(KotoSettingsKeys.notificationsPerDay) private var notificationsPerDay: Int = 2
    @AppStorage(KotoSettingsKeys.notificationContentMix) private var notificationContentMixRaw: String = StudyNotificationContentMix.mixed.rawValue
    @AppStorage(GeminiConfigStore.defaultEngineKey) private var defaultEngineRaw: String = TranslationEnginePreference.auto.rawValue
    @AppStorage(SupabaseConfig.authorNameKey) private var authorName: String = "Bạn học Kotonou"
    @AppStorage(SupabaseConfig.urlOverrideKey) private var supabaseURLOverride: String = ""
    @AppStorage(SupabaseConfig.anonKeyOverrideKey) private var supabaseAnonKeyOverride: String = ""

    @State private var stats: DictionaryStats?
    @State private var didClearHistory = false
    @State private var didClearAllCaches = false
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var grammarCacheBytes: Int64 = 0
    @State private var translationCacheBytes: Int64 = 0
    @State private var handwritingCacheBytes: Int64 = 0
    @State private var geminiAPIKeyInput: String = ""
    @State private var geminiProxyURLInput: String = ""
    @State private var customModelIDInput: String = ""
    @State private var isShowingGeminiAdvanced = false
    @State private var isTestingGemini = false
    @State private var isRefreshingModels = false
    @State private var discoveredModels: [DiscoveredGeminiModel] = []
    @State private var modelsLastUpdated: Date?
    @State private var geminiStatusMessage: String?
    @State private var geminiStatusSuccess: Bool = false
    @State private var isShowingSupabaseAdvanced = false
    @State private var exportDocument: KotonouPackageDocument?
    @State private var isExportingPackage = false
    @State private var isImportingPackage = false
    @State private var transferMessage: String?
    @State private var isTestingSupabase = false
    @State private var connectionResult: SupabaseConnectionResult?
    @State private var notificationAuthStatus: StudyNotificationAuthorization = .notDetermined
    @State private var isSendingTestNotification = false

    private let sampleSentence = "日本語の発音をテストしています。Kotonouへようこそ。"

    public init(onSelectSavedEntry: ((DictionarySelection) -> Void)? = nil) {
        self.onSelectSavedEntry = onSelectSavedEntry
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    KotonouBrandMark(size: .regular)
                    Spacer()
                    Text("Từ điển Nhật – Việt")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KotoTheme.inkSecondary)
                }
                .padding(.vertical, 4)
            }

            Section {
                Picker("Chế độ phát âm", selection: $engineModeRaw) {
                    ForEach(TTSEngineMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }

                Picker("Giọng Apple Offline", selection: $selectedVoiceID) {
                    Text("Tự động (Tốt nhất)").tag("")
                    ForEach(speechService.availableJapaneseVoices) { voice in
                        Text(voice.pickerLabel).tag(voice.identifier)
                    }
                }

                Picker("Tốc độ đọc", selection: $speedPresetRaw) {
                    ForEach(SpeechSpeedPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    speechService.speakSentence(sampleSentence)
                } label: {
                    let speaking = speechService.isSpeaking(sampleSentence)
                    HStack(spacing: 8) {
                        Image(systemName: speaking ? "waveform" : "speaker.wave.2.fill")
                            .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: speaking)
                        Text(speaking ? "Đang phát mẫu câu..." : "Nghe thử giọng đọc")
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                }

                HStack {
                    Text("Bộ nhớ đệm âm thanh Neural")
                    Spacer()
                    Text("\(speechService.cachedClipCount) tệp (\(formattedCacheSize))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                if speechService.cachedClipCount > 0 {
                    Button(role: .destructive) {
                        speechService.clearTTSCache()
                    } label: {
                        Label("Xoá bộ nhớ đệm TTS", systemImage: "trash")
                    }
                }

                if !speechService.hasEnhancedOrPremiumVoiceInstalled {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.top, 1)
                        Text("Mẹo: Khi dùng ngoại tuyến hoàn toàn, bạn có thể tải giọng tiếng Nhật Nâng cao / Premium miễn phí (Kyoko, Otoya, Hattori) trong Cài đặt hệ thống → Trợ năng → Nội dung được đọc → Giọng nói → Tiếng Nhật.")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Giọng đọc tiếng Nhật")
            }

            Section("Giao diện & Mục tiêu học") {
                Picker("Chế độ hiển thị", selection: $appAppearanceRaw) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Cấp độ tiếng Nhật mục tiêu", selection: $targetJLPTLevel) {
                    ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                        Text(KotoTheme.studyTierDisplayName(for: level, showJLPT: showJLPTBadges)).tag(level)
                    }
                }

                Toggle("Hiển thị Furigana mặc định", isOn: $showFuriganaByDefault)
                Toggle("Hiển thị nhãn JLPT (N5–N1)", isOn: $showJLPTBadges)

                #if os(iOS)
                Picker("Bộ nhận diện viết tay", selection: $handwritingBackendRaw) {
                    ForEach(HandwritingBackendPreference.allCases) { pref in
                        Text(pref.title).tag(pref.rawValue)
                    }
                }
                #endif
            }

            Section {
                Toggle("Gợi ý từ vựng & ngữ pháp mỗi ngày", isOn: $notificationsEnabled)
                    .onChange(of: notificationsEnabled) { _, newValue in
                        Task { await handleNotificationsToggle(enabled: newValue) }
                    }

                if notificationAuthStatus == .denied && notificationsEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Quyền thông báo đang bị tắt trong Cài đặt hệ thống.")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.hanVietAccent)
                        #if os(iOS)
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            Button("Mở Cài đặt") {
                                openURL(settingsURL)
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                        }
                        #endif
                    }
                }

                Picker("Tần suất mỗi ngày", selection: Binding(
                    get: { StudyNotificationManager.clampedFrequency(notificationsPerDay) },
                    set: { next in
                        notificationsPerDay = StudyNotificationManager.clampedFrequency(next)
                        Task { await rescheduleStudyNotifications() }
                    }
                )) {
                    Text("1 lần").tag(1)
                    Text("2 lần").tag(2)
                    Text("3 lần / ngày").tag(3)
                }
                .pickerStyle(.segmented)
                .disabled(!notificationsEnabled)

                Picker("Nội dung gợi ý", selection: $notificationContentMixRaw) {
                    ForEach(StudyNotificationContentMix.allCases) { mix in
                        Text(mix.title).tag(mix.rawValue)
                    }
                }
                .disabled(!notificationsEnabled)
                .onChange(of: notificationContentMixRaw) { _, _ in
                    if notificationsEnabled {
                        Task { await rescheduleStudyNotifications() }
                    }
                }

                HStack {
                    Text("Khung giờ nhẹ nhàng")
                    Spacer()
                    Text(StudyNotificationManager.slotSummary(forPerDay: notificationsPerDay))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                Button {
                    Task { await sendPreviewNotification() }
                } label: {
                    HStack(spacing: 8) {
                        Label(
                            isSendingTestNotification ? "Đang lên lịch..." : "Gửi thử thông báo (sau 5 giây)",
                            systemImage: "bell.badge"
                        )
                        Spacer()
                        if isSendingTestNotification {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isSendingTestNotification)
            } header: {
                Text("Nhắc học nhẹ nhàng")
            } footer: {
                Text("Tối đa 3 thông báo/ngày vào khung giờ ban ngày, tự tránh lặp lại 60 mục gần nhất.")
            }

            Section {
                Toggle("Tự động dịch mục tiếng Anh sang tiếng Việt", isOn: $autoTranslateEnglishEntries)
                Text("Khi tắt, mục [EN] hiển thị tức thì và giống hệt nhau cả ngoại tuyến lẫn trực tuyến (nút \"Dịch\" luôn sẵn sàng một chạm). Khi bật, mục [EN] tự động dịch qua bộ máy miễn phí (không tốn quota Gemini) khi có mạng và lưu cục bộ để xem ngoại tuyến.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)

                Picker("Mô hình dịch mặc định", selection: $defaultEngineRaw) {
                    ForEach(TranslationEnginePreference.allCases) { engine in
                        if engine == .customModel && customModelIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && defaultEngineRaw != engine.rawValue {
                            EmptyView()
                        } else {
                            let label = engine.isCloudAI
                                ? engine.resolvedDisplayLabel(configStore: dependencies.geminiConfigStore)
                                : "\(engine.title) • \(engine.subtitle)"
                            Text(label).tag(engine.rawValue)
                        }
                    }
                }

                HStack {
                    Text("Apple Intelligence (trên thiết bị)")
                    Spacer()
                    if dependencies.appleFoundationClient.isAvailable {
                        Text("Sẵn sàng • Miễn phí")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.jlptColor(for: 5))
                    } else {
                        Text(dependencies.appleFoundationClient.unavailabilityReason ?? "Chưa hỗ trợ")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                SecureField("Khoá API Google AI Studio (Keychain)", text: $geminiAPIKeyInput)
                    .autocorrectionDisabled()

                HStack {
                    Text("Danh mục model Google AI")
                    Spacer()
                    if discoveredModels.isEmpty {
                        Text("Chưa làm mới")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    } else if let modelsLastUpdated {
                        HStack(spacing: 4) {
                            Text("\(discoveredModels.count) mô hình •")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(KotoTheme.inkSecondary)
                            Text(modelsLastUpdated, style: .relative)
                                .font(.caption)
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                    } else {
                        Text("\(discoveredModels.count) mô hình")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }

                Button {
                    Task {
                        await refreshGeminiModels(force: true)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Label(
                            isRefreshingModels ? "Đang làm mới danh sách..." : "Làm mới danh sách model",
                            systemImage: "arrow.clockwise"
                        )
                        Spacer()
                        if isRefreshingModels {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isRefreshingModels || geminiAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                DisclosureGroup("Cấu hình nâng cao (Model & Proxy)", isExpanded: $isShowingGeminiAdvanced) {
                    if !discoveredModels.isEmpty {
                        Picker("Chọn model trực tiếp", selection: $customModelIDInput) {
                            Text("Tự động theo nhóm").tag("")
                            ForEach(discoveredModels) { model in
                                Text("\(model.id) (\(model.displayName))").tag(model.id)
                            }
                        }
                    }
                    TextField("Custom Model ID (tuỳ chọn)", text: $customModelIDInput)
                        .autocorrectionDisabled()
                    TextField("Proxy HTTPS tuỳ chọn (https://...)", text: $geminiProxyURLInput)
                        .autocorrectionDisabled()
                }
                .onChange(of: isShowingGeminiAdvanced) { _, expanded in
                    if expanded && dependencies.geminiConfigStore.isConfigured {
                        Task {
                            if await dependencies.geminiCatalogService.isExpired() {
                                await refreshGeminiModels(force: false)
                            }
                        }
                    }
                }

                Button {
                    saveGeminiConfig(refreshIfExpired: true)
                } label: {
                    Label("Lưu cấu hình", systemImage: "key.fill")
                }

                Button {
                    Task {
                        await testGeminiConnection()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Label(
                            isTestingGemini ? "Đang kiểm tra kết nối..." : "Kiểm tra kết nối (\(activeTestModelID))",
                            systemImage: "sparkles"
                        )
                        Spacer()
                        if isTestingGemini {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isTestingGemini)

                if dependencies.geminiConfigStore.isConfigured {
                    Button(role: .destructive) {
                        clearGeminiConfig()
                    } label: {
                        Label("Xoá khoá Google AI khỏi Keychain", systemImage: "trash")
                    }
                }

                if let geminiStatusMessage {
                    Text(geminiStatusMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(geminiStatusSuccess ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Dùng chung 1 khoá Google AI Studio (lưu bảo mật trong Keychain). Kotonou tự động khám phá và cập nhật model mới khi bạn làm mới danh sách hoặc khi model cũ ngừng hoạt động. Apple Intelligence & Google Translate luôn khả dụng không tốn API quota.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)

                Button(role: .destructive) {
                    clearTranslationCachesOnly()
                } label: {
                    Label("Xoá bộ nhớ đệm dịch", systemImage: "arrow.triangle.2.circlepath.circle")
                }
            } header: {
                Text("Dịch thuật & Mô hình AI")
            }

            Section("Đồng bộ & Chia sẻ nghĩa") {
                TextField("Tên hiển thị của bạn", text: $authorName)

                HStack {
                    Text("Trạng thái Supabase")
                    Spacer()
                    let sync = dependencies.supabaseSyncService
                    if !sync.currentConfig.isConfigured {
                        Text("Chế độ cục bộ")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    } else if sync.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else if let last = sync.lastSyncDate {
                        Text(last, style: .relative)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.jlptColor(for: 5))
                    } else {
                        Text("Sẵn sàng")
                            .font(.caption)
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                }

                if dependencies.supabaseSyncService.currentConfig.isConfigured {
                    Button {
                        Task {
                            await dependencies.supabaseSyncService.syncDelta(context: modelContext)
                        }
                    } label: {
                        Label("Đồng bộ ngay", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        Task {
                            isTestingSupabase = true
                            connectionResult = await dependencies.supabaseSyncService.testConnection()
                            isTestingSupabase = false
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Label("Kiểm tra kết nối Supabase", systemImage: "network")
                            Spacer()
                            if isTestingSupabase {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isTestingSupabase)
                }

                if let connectionResult {
                    Text(connectionResult.message)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(connectionResult.isSuccess ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let syncError = dependencies.supabaseSyncService.lastSyncError, !syncError.isEmpty {
                    Text("Lỗi gần nhất: \(syncError)")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.hanVietAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                DisclosureGroup("Cấu hình Supabase tuỳ chỉnh", isExpanded: $isShowingSupabaseAdvanced) {
                    TextField("Project URL (https://xxx.supabase.co)", text: $supabaseURLOverride)
                        .autocorrectionDisabled()
                    SecureField("Public Anon Key", text: $supabaseAnonKeyOverride)
                }

                Button {
                    do {
                        let data = try MeaningTransferService.exportPackageData(context: modelContext)
                        exportDocument = KotonouPackageDocument(data: data)
                        isExportingPackage = true
                    } catch {
                        transferMessage = "Không thể xuất tệp: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Xuất gói ghi chú & nghĩa (.kotonou)", systemImage: "square.and.arrow.up")
                }

                Button {
                    isImportingPackage = true
                } label: {
                    Label("Nhập gói .kotonou (AirDrop / Tệp)", systemImage: "square.and.arrow.down")
                }

                if let transferMessage {
                    Text(transferMessage)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                }
            }

            Section("Học tập & Lưu trữ") {
                Button {
                    HapticService.selection()
                    isShowingSavedSheet = true
                } label: {
                    HStack {
                        Label("Từ đã lưu", systemImage: "bookmark.fill")
                            .foregroundStyle(KotoTheme.inkPrimary)
                        Spacer()
                        Text("\(savedItems.count)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                }
            }

            Section("Lịch sử tra cứu") {
                HStack {
                    Text("Số mục đã lưu")
                    Spacer()
                    Text("\(dependencies.searchHistoryStore.entries.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Button(role: .destructive) {
                    clearSearchHistory()
                } label: {
                    Label("Xoá toàn bộ lịch sử tra cứu", systemImage: "trash")
                }
                .disabled(dependencies.searchHistoryStore.entries.isEmpty)

                if didClearHistory {
                    Text("Đã xoá lịch sử tra cứu.")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            Section("Dung lượng & Bộ nhớ đệm") {
                HStack {
                    Text("TTS + bộ đệm tạm")
                    Spacer()
                    Text(formattedTotalRuntimeCacheSize)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                HStack {
                    Text("Mẫu nét viết tay (v14)")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: handwritingCacheBytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                Button(role: .destructive) {
                    clearAllRuntimeCaches()
                } label: {
                    Label("Xoá bộ nhớ đệm", systemImage: "internaldrive")
                }

                if didClearAllCaches {
                    Text("Đã xoá bộ nhớ đệm dịch.")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.jlptColor(for: 5))
                }
            }

            Section("Dữ liệu từ điển ngoại tuyến") {
                if let stats {
                    statRow("Từ vựng", count: stats.vocabCount)
                    statRow("Hán tự", count: stats.kanjiCount)
                    statRow("Ngữ pháp", count: stats.grammarCount)
                    statRow("Ví dụ", count: stats.examplesCount)
                } else {
                    ProgressView("Đang đọc thống kê...")
                }
            }

            #if os(macOS)
            Section("Phím tắt macOS") {
                HStack {
                    Text("Tìm kiếm trong ứng dụng")
                    Spacer()
                    Text("⌘ K").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Tra cứu nhanh trên Menu Bar")
                    Spacer()
                    Text("⌘ ⇧ J").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(AmbientCanvasView())
        .overlay(alignment: .bottom) {
            if let toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(KotoTheme.jlptColor(for: 5))
                    Text(toastMessage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .liquidGlassCapsule(interactive: false)
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : Motion.safariSnappy, value: toastMessage)
        .navigationTitle("Cài đặt")
        .sheet(isPresented: $isShowingSavedSheet) {
            SavedItemsSheetView { selection in
                onSelectSavedEntry?(selection)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 500)
        #endif
        .onAppear {
            speechService.refreshAvailableVoices()
            speechService.refreshCacheStats()
            loadGeminiInputs()
            refreshRuntimeCacheSizes()
        }
        .task {
            notificationAuthStatus = await dependencies.studyNotificationManager.authorizationStatus()
            if let snapshot = await dependencies.geminiCatalogService.cachedSnapshot() {
                discoveredModels = snapshot.models
                modelsLastUpdated = snapshot.fetchedAt
            }
            if stats == nil, let db = dependencies.database {
                stats = try? await db.fetchStats()
            }
        }
        .fileExporter(
            isPresented: $isExportingPackage,
            document: exportDocument,
            contentType: .kotonouPackage,
            defaultFilename: "Kotonou_Meanings.kotonou"
        ) { result in
            switch result {
            case .success:
                transferMessage = "Đã xuất gói .kotonou thành công."
            case .failure(let error):
                transferMessage = "Xuất thất bại: \(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $isImportingPackage,
            allowedContentTypes: [.kotonouPackage, .legacyKotovnPackage, .json]
        ) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    let data = try Data(contentsOf: url)
                    let summary = try MeaningTransferService.importPackageData(data, into: modelContext)
                    transferMessage = "Đã nhập: +\(summary.notesAdded) ghi chú mới, gộp \(summary.notesMerged), +\(summary.sharedAdded) nghĩa chia sẻ."
                } catch {
                    transferMessage = "Nhập thất bại: \(error.localizedDescription)"
                }
            case .failure(let error):
                transferMessage = "Không chọn được tệp: \(error.localizedDescription)"
            }
        }
    }

    private var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: speechService.cachedBytes, countStyle: .file)
    }

    private var formattedTotalRuntimeCacheSize: String {
        let total = speechService.cachedBytes + grammarCacheBytes + translationCacheBytes
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private var activeTestModelID: String {
        let pref = TranslationEnginePreference(rawValue: defaultEngineRaw) ?? .auto
        if pref.isCloudAI {
            return dependencies.geminiConfigStore.resolvedModelID(for: pref)
        }
        return dependencies.geminiConfigStore.resolvedModelID(for: .fast)
    }

    private func loadGeminiInputs() {
        geminiAPIKeyInput = dependencies.geminiConfigStore.apiKey
        geminiProxyURLInput = dependencies.geminiConfigStore.proxyURLString
        customModelIDInput = dependencies.geminiConfigStore.customModelID
    }

    private func saveGeminiConfig(refreshIfExpired: Bool = false) {
        let trimmedNewKey = geminiAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyChanged = trimmedNewKey != dependencies.geminiConfigStore.apiKey
        dependencies.geminiConfigStore.apiKey = geminiAPIKeyInput
        dependencies.geminiConfigStore.proxyURLString = geminiProxyURLInput
        dependencies.geminiConfigStore.customModelID = customModelIDInput
        geminiStatusSuccess = dependencies.geminiConfigStore.isConfigured
        geminiStatusMessage = dependencies.geminiConfigStore.isConfigured
            ? "Đã lưu cấu hình vào Keychain (\(activeTestModelID))."
            : "Đã xoá khoá API; hệ thống dùng Apple Intelligence, Google Online & Apple Offline."

        if refreshIfExpired && !trimmedNewKey.isEmpty && keyChanged {
            Task {
                await refreshGeminiModels(force: true)
            }
        }
    }

    private func refreshGeminiModels(force: Bool) async {
        dependencies.geminiConfigStore.apiKey = geminiAPIKeyInput
        guard !dependencies.geminiConfigStore.apiKey.isEmpty else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        do {
            let snapshot = try await dependencies.geminiCatalogService.refreshCatalog(force: force)
            discoveredModels = snapshot.models
            modelsLastUpdated = snapshot.fetchedAt
            let fastID = dependencies.geminiConfigStore.resolvedModelID(for: .fast)
            let balancedID = dependencies.geminiConfigStore.resolvedModelID(for: .balanced)
            geminiStatusSuccess = true
            geminiStatusMessage = "Đã cập nhật \(snapshot.models.count) model • Nhanh: \(fastID) • Chuyên sâu: \(balancedID)"
        } catch {
            geminiStatusSuccess = false
            geminiStatusMessage = error.localizedDescription
        }
    }

    private func clearGeminiConfig() {
        dependencies.geminiConfigStore.clearConfiguration()
        geminiAPIKeyInput = ""
        geminiProxyURLInput = ""
        customModelIDInput = ""
        geminiStatusSuccess = false
        geminiStatusMessage = "Đã xoá khoá Google AI khỏi Keychain."
    }

    private func testGeminiConnection() async {
        saveGeminiConfig(refreshIfExpired: false)
        isTestingGemini = true
        if !dependencies.geminiConfigStore.apiKey.isEmpty {
            let expired = await dependencies.geminiCatalogService.isExpired()
            if expired, let snapshot = try? await dependencies.geminiCatalogService.refreshCatalog(force: false) {
                discoveredModels = snapshot.models
                modelsLastUpdated = snapshot.fetchedAt
            }
        }
        let result = await dependencies.geminiClient.testConnection(modelID: activeTestModelID)
        isTestingGemini = false
        geminiStatusSuccess = result.isSuccess
        geminiStatusMessage = result.message
    }

    private func refreshRuntimeCacheSizes() {
        grammarCacheBytes = GrammarTranslationService.shared.cacheByteSize()
        handwritingCacheBytes = HandwritingTemplateStore.currentCacheByteSize()
        Task {
            translationCacheBytes = await dependencies.translationCache.cacheByteSize()
        }
    }

    private func clearTranslationCachesOnly() {
        GrammarTranslationService.shared.clearCache()
        Task {
            await dependencies.translationCache.clearAll()
            didClearAllCaches = true
            refreshRuntimeCacheSizes()
            showToast("Đã xoá bộ nhớ đệm dịch")
        }
    }

    private func clearAllRuntimeCaches() {
        speechService.clearTTSCache()
        GrammarTranslationService.shared.clearCache()
        Task {
            await dependencies.translationCache.clearAll()
            didClearAllCaches = true
            refreshRuntimeCacheSizes()
            showToast("Đã xoá bộ nhớ đệm TTS & dịch")
        }
    }

    private func showToast(_ message: String) {
        HapticService.notification(.success)
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    private func handleNotificationsToggle(enabled: Bool) async {
        if !enabled {
            await dependencies.studyNotificationManager.cancelAllStudyNotifications()
            return
        }
        var status = await dependencies.studyNotificationManager.authorizationStatus()
        if status == .notDetermined {
            let granted = await dependencies.studyNotificationManager.requestAuthorization()
            status = granted ? .authorized : .denied
        }
        notificationAuthStatus = status
        if status == .authorized {
            await rescheduleStudyNotifications()
            showToast("Đã bật nhắc học nhẹ nhàng")
        }
    }

    private func rescheduleStudyNotifications() async {
        let mix = StudyNotificationContentMix(rawValue: notificationContentMixRaw) ?? .mixed
        await dependencies.studyNotificationManager.reschedule(
            database: dependencies.database,
            enabled: notificationsEnabled && notificationAuthStatus == .authorized,
            perDay: StudyNotificationManager.clampedFrequency(notificationsPerDay),
            mix: mix
        )
    }

    private func sendPreviewNotification() async {
        isSendingTestNotification = true
        defer { isSendingTestNotification = false }
        let mix = StudyNotificationContentMix(rawValue: notificationContentMixRaw) ?? .mixed
        let ok = await dependencies.studyNotificationManager.schedulePreviewNotification(
            database: dependencies.database,
            mix: mix
        )
        notificationAuthStatus = await dependencies.studyNotificationManager.authorizationStatus()
        if ok {
            showToast("Sẽ gửi thông báo thử sau 5 giây")
        } else {
            showToast("Chưa thể gửi thông báo thử")
        }
    }

    private func statRow(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .font(.body.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private func clearSearchHistory() {
        dependencies.searchHistoryStore.clearAll()
        try? modelContext.delete(model: SearchHistoryItem.self)
        try? modelContext.save()
        didClearHistory = true
    }
}
