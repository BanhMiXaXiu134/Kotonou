import SwiftData
import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \SearchHistoryItem.timestamp, order: .reverse) private var historyItems: [SearchHistoryItem]
    @Query(sort: \SavedItem.createdAt, order: .reverse) private var savedItems: [SavedItem]
    @State private var isShowingSavedSheet = false

    public var onSelectSavedEntry: ((DictionarySelection) -> Void)? = nil

    @AppStorage(SpeechService.engineModeKey) private var engineModeRaw: String = TTSEngineMode.neuralCached.rawValue
    @AppStorage(SpeechService.voiceIdentifierKey) private var selectedVoiceID: String = ""
    @AppStorage(SpeechService.speedPresetKey) private var speedPresetRaw: String = SpeechSpeedPreset.natural.rawValue
    @AppStorage("showFuriganaByDefault") private var showFuriganaByDefault: Bool = true
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.light.rawValue
    @AppStorage("targetJLPTLevel") private var targetJLPTLevel: Int = 5
    @AppStorage(SupabaseConfig.authorNameKey) private var authorName: String = "Bạn học Kotonou"
    @AppStorage(SupabaseConfig.urlOverrideKey) private var supabaseURLOverride: String = ""
    @AppStorage(SupabaseConfig.anonKeyOverrideKey) private var supabaseAnonKeyOverride: String = ""

    @State private var stats: DictionaryStats?
    @State private var didClearHistory = false
    @State private var didClearAllCaches = false
    @State private var grammarCacheBytes: Int64 = 0
    @State private var handwritingCacheBytes: Int64 = 0
    @State private var isShowingSupabaseAdvanced = false
    @State private var exportDocument: KotonouPackageDocument?
    @State private var isExportingPackage = false
    @State private var isImportingPackage = false
    @State private var transferMessage: String?
    @State private var isTestingSupabase = false
    @State private var connectionResult: SupabaseConnectionResult?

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

                Picker("Trình độ JLPT mục tiêu", selection: $targetJLPTLevel) {
                    ForEach([5, 4, 3, 2, 1], id: \.self) { level in
                        Text("JLPT N\(level)").tag(level)
                    }
                }

                Toggle("Hiển thị Furigana mặc định", isOn: $showFuriganaByDefault)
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
                .disabled(dependencies.searchHistoryStore.entries.isEmpty && historyItems.isEmpty)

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
                    Text("Đã dọn sạch bộ nhớ đệm TTS & dịch ngữ pháp.")
                        .font(.caption)
                        .foregroundStyle(.green)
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
            refreshRuntimeCacheSizes()
        }
        .task {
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
        let total = speechService.cachedBytes + grammarCacheBytes
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func refreshRuntimeCacheSizes() {
        grammarCacheBytes = GrammarTranslationService.shared.cacheByteSize()
        handwritingCacheBytes = HandwritingTemplateStore.currentCacheByteSize()
    }

    private func clearAllRuntimeCaches() {
        speechService.clearTTSCache()
        GrammarTranslationService.shared.clearCache()
        didClearAllCaches = true
        refreshRuntimeCacheSizes()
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
        for item in historyItems {
            modelContext.delete(item)
        }
        try? modelContext.save()
        didClearHistory = true
    }
}
