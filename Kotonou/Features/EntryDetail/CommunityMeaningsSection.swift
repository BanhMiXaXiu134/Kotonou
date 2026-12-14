import SwiftData
import SwiftUI

/// Displays personal on-device notes (`UserEntryNote`) and synced Supabase community meanings
/// (`CommunityMeaningCache`) inside `VocabDetailView` and `KanjiDetailView`.
public struct CommunityMeaningsSection: View {
    public let entryKey: String
    public let headword: String
    public var externalAddTrigger: Int = 0

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Query private var personalNotes: [UserEntryNote]
    @Query private var communityItems: [CommunityMeaningCache]

    @State private var isShowingAddSheet = false
    @State private var editingCommunityItem: CommunityMeaningCache?

    public init(entryKey: String, headword: String, externalAddTrigger: Int = 0) {
        self.entryKey = entryKey
        self.headword = headword
        self.externalAddTrigger = externalAddTrigger
        let key = entryKey
        _personalNotes = Query(filter: #Predicate<UserEntryNote> { $0.entryKey == key })
        _communityItems = Query(
            filter: #Predicate<CommunityMeaningCache> { $0.entryKey == key && !$0.isHiddenLocally && $0.syncState != "pendingDelete" },
            sort: [
                SortDescriptor(\CommunityMeaningCache.upvotes, order: .reverse),
                SortDescriptor(\CommunityMeaningCache.createdAt, order: .reverse)
            ]
        )
    }

    private var personalNote: UserEntryNote? {
        personalNotes.first
    }

    private var hasPersonalContent: Bool {
        guard let note = personalNote else { return false }
        return !note.customMeanings.isEmpty
            || !note.personalNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(note.customExampleJP ?? "").isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DetailSectionHeader("Nghĩa bổ sung & Cộng đồng", systemImage: "person.2.wave.2")

                Button {
                    HapticService.selection()
                    isShowingAddSheet = true
                } label: {
                    Label("Thêm nghĩa", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                }
                .buttonStyle(.tactile)
            }

            if let note = personalNote, hasPersonalContent {
                personalNoteCard(note)
            }

            if !communityItems.isEmpty {
                VStack(spacing: 10) {
                    ForEach(communityItems) { item in
                        communityCard(item)
                    }
                }
            } else if !hasPersonalContent {
                Text("Chưa có ghi chú cá nhân hoặc nghĩa cộng đồng nào cho mục này.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkTertiary)
            }
        }
        .task(id: entryKey) {
            await dependencies.supabaseSyncService.fetchEntryMeanings(entryKey: entryKey, context: modelContext)
        }
        .onChange(of: externalAddTrigger) { _, newVal in
            if newVal > 0 {
                isShowingAddSheet = true
            }
        }
        .sheet(isPresented: $isShowingAddSheet) {
            let existing = personalNote
            AddEditMeaningSheet(
                headword: headword,
                initialMeaning: existing?.customMeanings.joined(separator: "; ") ?? "",
                initialNote: existing?.personalNote ?? "",
                initialExampleJP: existing?.customExampleJP ?? "",
                initialExampleVI: existing?.customExampleVI ?? "",
                initialShareOnline: false,
                isEditingCommunity: false,
                isSupabaseConfigured: dependencies.supabaseSyncService.currentConfig.isConfigured
            ) { draft in
                handleAddSave(draft: draft, existingNote: existing)
            }
        }
        .sheet(item: $editingCommunityItem) { item in
            AddEditMeaningSheet(
                headword: headword,
                initialMeaning: item.meaningVI,
                initialNote: item.note ?? "",
                initialExampleJP: item.exampleJP ?? "",
                initialExampleVI: item.exampleVI ?? "",
                initialShareOnline: true,
                isEditingCommunity: true,
                isSupabaseConfigured: dependencies.supabaseSyncService.currentConfig.isConfigured
            ) { draft in
                handleEditCommunitySave(item: item, draft: draft)
            }
        }
    }

    // MARK: - Persistence Callbacks (Executed only when saving)

    private func handleAddSave(draft: MeaningDraft, existingNote: UserEntryNote?) {
        HapticService.impact(.light)
        let trimmedMeaning = draft.meaningText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = draft.noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJP = draft.exampleJP.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVI = draft.exampleVI.trimmingCharacters(in: .whitespacesAndNewlines)

        if draft.shareOnline {
            let sync = dependencies.supabaseSyncService
            Task {
                _ = await sync.publishMeaning(
                    entryKey: entryKey,
                    headword: headword,
                    meaningVI: trimmedMeaning.isEmpty ? trimmedNote : trimmedMeaning,
                    note: trimmedMeaning.isEmpty ? nil : (trimmedNote.isEmpty ? nil : trimmedNote),
                    exampleJP: trimmedJP.isEmpty ? nil : trimmedJP,
                    exampleVI: trimmedVI.isEmpty ? nil : trimmedVI,
                    context: modelContext
                )
            }
        } else {
            let parsedMeanings = trimmedMeaning
                .split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            if let existingNote {
                existingNote.customMeanings = parsedMeanings
                existingNote.personalNote = trimmedNote
                existingNote.customExampleJP = trimmedJP.isEmpty ? nil : trimmedJP
                existingNote.customExampleVI = trimmedVI.isEmpty ? nil : trimmedVI
                existingNote.updatedAt = Date()
            } else {
                modelContext.insert(
                    UserEntryNote(
                        entryKey: entryKey,
                        headword: headword,
                        customMeanings: parsedMeanings,
                        personalNote: trimmedNote,
                        customExampleJP: trimmedJP.isEmpty ? nil : trimmedJP,
                        customExampleVI: trimmedVI.isEmpty ? nil : trimmedVI
                    )
                )
            }
            try? modelContext.save()
        }
    }

    private func handleEditCommunitySave(item: CommunityMeaningCache, draft: MeaningDraft) {
        HapticService.impact(.light)
        let trimmedMeaning = draft.meaningText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = draft.noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJP = draft.exampleJP.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVI = draft.exampleVI.trimmingCharacters(in: .whitespacesAndNewlines)
        let sync = dependencies.supabaseSyncService

        Task {
            await sync.updateOwnMeaning(
                item: item,
                meaningVI: trimmedMeaning,
                note: trimmedNote.isEmpty ? nil : trimmedNote,
                exampleJP: trimmedJP.isEmpty ? nil : trimmedJP,
                exampleVI: trimmedVI.isEmpty ? nil : trimmedVI,
                context: modelContext
            )
        }
    }

    // MARK: - Cards

    private func personalNoteCard(_ note: UserEntryNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Ghi chú riêng của bạn", systemImage: "lock.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)

                Spacer()

                Button("Sửa") {
                    HapticService.selection()
                    isShowingAddSheet = true
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .buttonStyle(.plain)
            }

            if !note.customMeanings.isEmpty {
                Text(note.customMeanings.joined(separator: "; "))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KotoTheme.inkPrimary)
            }

            if !note.personalNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(note.personalNote)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }

            if let exJP = note.customExampleJP, !exJP.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(exJP)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.inkPrimary)
                        InlineAudioButton(target: .sentence(exJP))
                    }
                    if let exVI = note.customExampleVI, !exVI.isEmpty {
                        Text(exVI)
                            .font(.caption2)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KotoTheme.aizomeSoftSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(KotoTheme.aizomeIndigo.opacity(0.22), lineWidth: 0.8)
        )
    }

    private func communityCard(_ item: CommunityMeaningCache) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.meaningVI)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KotoTheme.inkPrimary)

                    if let note = item.note, !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    HapticService.impact(.light)
                    Task {
                        await dependencies.supabaseSyncService.toggleUpvote(item: item, context: modelContext)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.didUpvoteLocally ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.caption2.weight(.bold))
                            .symbolEffect(.bounce, value: item.didUpvoteLocally)
                        Text("\(item.upvotes)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(item.didUpvoteLocally ? Color.white : KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        item.didUpvoteLocally ? KotoTheme.aizomeIndigo : KotoTheme.aizomeSoftSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.tactile)
            }

            if let exJP = item.exampleJP, !exJP.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exJP)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KotoTheme.inkPrimary)
                    if let exVI = item.exampleVI, !exVI.isEmpty {
                        Text(exVI)
                            .font(.caption2)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Text(item.authorName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(KotoTheme.inkTertiary)

                if item.syncState == "pendingUpload" {
                    Text("Đang chờ đồng bộ")
                        .font(.caption2)
                        .foregroundStyle(KotoTheme.jlptColor(for: 3))
                }

                Spacer()

                if item.isOwnContribution {
                    Button("Sửa") {
                        editingCommunityItem = item
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .buttonStyle(.plain)

                    Button("Xoá") {
                        Task {
                            await dependencies.supabaseSyncService.deleteOwnMeaning(item: item, context: modelContext)
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(KotoTheme.hanVietAccent)
                    .buttonStyle(.plain)
                } else {
                    Button("Ẩn") {
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            item.isHiddenLocally = true
                            try? modelContext.save()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(KotoTheme.inkTertiary)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
        )
    }
}

// MARK: - Isolated Local-State Editor Sheet (Zero SwiftData / @Observable Observation)

private struct MeaningDraft {
    let meaningText: String
    let noteText: String
    let exampleJP: String
    let exampleVI: String
    let shareOnline: Bool
}

private struct AddEditMeaningSheet: View {
    let headword: String
    let isEditingCommunity: Bool
    let isSupabaseConfigured: Bool
    let onSave: (MeaningDraft) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var meaningText: String
    @State private var noteText: String
    @State private var exampleJP: String
    @State private var exampleVI: String
    @State private var shareOnline: Bool

    init(
        headword: String,
        initialMeaning: String,
        initialNote: String,
        initialExampleJP: String,
        initialExampleVI: String,
        initialShareOnline: Bool,
        isEditingCommunity: Bool,
        isSupabaseConfigured: Bool,
        onSave: @escaping (MeaningDraft) -> Void
    ) {
        self.headword = headword
        self.isEditingCommunity = isEditingCommunity
        self.isSupabaseConfigured = isSupabaseConfigured
        self.onSave = onSave
        self._meaningText = State(initialValue: initialMeaning)
        self._noteText = State(initialValue: initialNote)
        self._exampleJP = State(initialValue: initialExampleJP)
        self._exampleVI = State(initialValue: initialExampleVI)
        self._shareOnline = State(initialValue: initialShareOnline)
    }

    private var canSave: Bool {
        !meaningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionCard(title: "NGHĨA TIẾNG VIỆT") {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Nhập nghĩa ngắn gọn hoặc ghi nhớ...", text: $meaningText, axis: .vertical)
                                .lineLimit(2...4)
                                .textFieldStyle(.plain)

                            Divider().overlay(KotoTheme.editorialSeparator)

                            TextField("Ghi chú mẹo nhớ / ngữ cảnh (tuỳ chọn)", text: $noteText, axis: .vertical)
                                .lineLimit(2...4)
                                .textFieldStyle(.plain)
                        }
                    }

                    sectionCard(title: "VÍ DỤ TỰ THÊM (TUỲ CHỌN)") {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Câu ví dụ tiếng Nhật", text: $exampleJP)
                                .textFieldStyle(.plain)

                            Divider().overlay(KotoTheme.editorialSeparator)

                            TextField("Nghĩa câu ví dụ tiếng Việt", text: $exampleVI)
                                .textFieldStyle(.plain)
                        }
                    }

                    if !isEditingCommunity {
                        sectionCard(title: "ĐỒNG BỘ") {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle("Chia sẻ với mọi người (Đồng bộ trực tuyến)", isOn: $shareOnline)
                                    .tint(KotoTheme.aizomeIndigo)

                                Text(syncHintText)
                                    .font(.caption)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LiquidGlassBackdrop())
            .navigationTitle(isEditingCommunity ? "Sửa nghĩa đã chia sẻ" : "Thêm nghĩa • \(headword)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        onSave(
                            MeaningDraft(
                                meaningText: meaningText,
                                noteText: noteText,
                                exampleJP: exampleJP,
                                exampleVI: exampleVI,
                                shareOnline: shareOnline
                            )
                        )
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 420)
        #endif
    }

    private var syncHintText: String {
        if !shareOnline {
            return "Chỉ lưu riêng tư trên thiết bị của bạn."
        }
        if isSupabaseConfigured {
            return "Nghĩa sẽ được tải lên máy chủ cộng đồng ngay khi bạn bấm Lưu."
        }
        return "Chưa cấu hình URL/Key Supabase trong Cài đặt. Nghĩa vẫn được xếp hàng đợi đồng bộ khi bạn cấu hình."
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(KotoTheme.inkSecondary)
                .padding(.leading, 4)

            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
                )
        }
    }
}
