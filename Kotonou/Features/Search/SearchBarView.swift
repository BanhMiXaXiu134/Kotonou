import SwiftUI

/// Floating Safari-style iOS 26/27 Liquid Glass search bar driven by a single shared `isSearchActive` binding
/// and one persistent trailing Liquid Glass orb that morphs cleanly between resting (History) and active (Cancel).
public struct SearchBarView: View {
    @Binding var query: String
    let liveKanaPreview: String?
    var liveRomajiPreview: (romaji: String, kana: String)? = nil
    let isSearching: Bool
    let isListeningVoice: Bool
    var isHandwritingActive: Bool = false
    var isFocused: FocusState<Bool>.Binding
    @Binding var isSearchActive: Bool
    var promptText: String = "Tra Kanji, Kana, Romaji, Tiếng Việt..."
    var onSubmitSearch: () -> Void
    var onApplyKanaConversion: (() -> Void)? = nil
    var onOpenHandwriting: () -> Void
    var onRequestKeyboardFromHandwriting: (() -> Void)? = nil
    var onOpenOCR: () -> Void
    var onToggleVoice: () -> Void
    var onOpenHistory: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @State private var hasQuery: Bool = false
    @State private var hasRomajiPreview: Bool = false
    @Namespace private var searchGlassNS

    public init(
        query: Binding<String>,
        liveKanaPreview: String?,
        liveRomajiPreview: (romaji: String, kana: String)? = nil,
        isSearching: Bool,
        isListeningVoice: Bool = false,
        isHandwritingActive: Bool = false,
        isFocused: FocusState<Bool>.Binding,
        isSearchActive: Binding<Bool>,
        promptText: String = "Tra Kanji, Kana, Romaji, Tiếng Việt...",
        onSubmitSearch: @escaping () -> Void = {},
        onApplyKanaConversion: (() -> Void)? = nil,
        onOpenHandwriting: @escaping () -> Void = {},
        onRequestKeyboardFromHandwriting: (() -> Void)? = nil,
        onOpenOCR: @escaping () -> Void = {},
        onToggleVoice: @escaping () -> Void = {},
        onOpenHistory: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self._query = query
        self.liveKanaPreview = liveKanaPreview
        self.liveRomajiPreview = liveRomajiPreview
        self.isSearching = isSearching
        self.isListeningVoice = isListeningVoice
        self.isHandwritingActive = isHandwritingActive
        self.isFocused = isFocused
        self._isSearchActive = isSearchActive
        self.promptText = promptText
        self.onSubmitSearch = onSubmitSearch
        self.onApplyKanaConversion = onApplyKanaConversion
        self.onOpenHandwriting = onOpenHandwriting
        self.onRequestKeyboardFromHandwriting = onRequestKeyboardFromHandwriting
        self.onOpenOCR = onOpenOCR
        self.onToggleVoice = onToggleVoice
        self.onOpenHistory = onOpenHistory
        self.onCancel = onCancel
    }

    private var currentRomajiPair: (romaji: String, kana: String)? {
        if let liveRomajiPreview {
            return liveRomajiPreview
        }
        if let liveKanaPreview {
            return (query, liveKanaPreview)
        }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveGlassContainer(spacing: 16) {
                HStack(spacing: 10) {
                    searchPill
                        .adaptiveGlassEffectID("searchCapsule", in: searchGlassNS)
                        .adaptiveGlassTransitionMatchedGeometry()

                    trailingOrbButton
                        .adaptiveGlassEffectID("searchTrailingOrb", in: searchGlassNS)
                        .adaptiveGlassTransitionMatchedGeometry()
                }
            }

            if hasRomajiPreview, let pair = currentRomajiPair {
                RomajiConversionPill(romaji: pair.romaji, kana: pair.kana) {
                    if let onApplyKanaConversion {
                        onApplyKanaConversion()
                    } else {
                        query = pair.kana
                    }
                }
                .padding(.leading, 4)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity
                                .combined(with: .move(edge: .top))
                                .combined(with: .scale(scale: 0.96, anchor: .top)),
                            removal: .opacity
                                .combined(with: .scale(scale: 0.96, anchor: .top))
                        )
                )
            }
        }
        .onAppear {
            hasQuery = !query.isEmpty
            hasRomajiPreview = currentRomajiPair != nil
        }
        .onChange(of: query.isEmpty) { _, isEmpty in
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy) {
                hasQuery = !isEmpty
            }
        }
        .onChange(of: currentRomajiPair?.kana) { _, newKana in
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy) {
                hasRomajiPreview = newKana != nil
            }
        }
    }

    private var searchPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: isSearchActive ? .bold : .semibold))
                .foregroundStyle(isSearchActive ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                .scaleEffect(isSearchActive && !reduceMotion ? 1.05 : 1.0)

            ZStack(alignment: .leading) {
                TextField(promptText, text: $query)
                    .font(.body)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    #endif
                    .focused(isFocused)
                    .onSubmit(onSubmitSearch)
                    // Keep typing 100% crisp at 120Hz without per-keystroke text layout animation.
                    .transaction { $0.animation = nil }

                if isHandwritingActive, let onRequestKeyboardFromHandwriting {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onRequestKeyboardFromHandwriting()
                        }
                }
            }

            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }

            if hasQuery {
                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy) {
                        query = ""
                    }
                    if !isHandwritingActive {
                        isFocused.wrappedValue = true
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(KotoTheme.inkTertiary)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Xoá tìm kiếm")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(KotoTheme.editorialSeparator)
                        .frame(width: 1, height: 18)

                    Button(action: onOpenHandwriting) {
                        Image(systemName: "scribble.variable")
                            .font(.system(size: 15, weight: isHandwritingActive ? .bold : .medium))
                            .foregroundStyle(isHandwritingActive ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .padding(4)
                            .background(
                                isHandwritingActive ? KotoTheme.aizomeSoftSurface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.tactile)
                    .help("Vẽ Kana / Kanji")
                    .accessibilityLabel("Vẽ Kana / Kanji")

                    Button(action: onOpenOCR) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    .buttonStyle(.tactile)
                    .help("Quét chữ tiếng Nhật (OCR)")
                    .accessibilityLabel("Quét chữ tiếng Nhật OCR")

                    Button(action: onToggleVoice) {
                        Image(systemName: isListeningVoice ? "waveform" : "mic.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isListeningVoice ? KotoTheme.hanVietAccent : KotoTheme.inkSecondary)
                    }
                    .buttonStyle(.tactile)
                    .help(isListeningVoice ? "Dừng nhận giọng nói" : "Tìm bằng giọng nói")
                    .accessibilityLabel("Tìm bằng giọng nói")
                }
                .transition(.scale(scale: 0.78).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .liquidGlassCapsule(
            tint: isSearchActive ? KotoTheme.aizomeIndigo.opacity(0.06) : nil,
            interactive: false
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    isSearchActive ? KotoTheme.aizomeIndigo.opacity(0.28) : Color.clear,
                    lineWidth: 1.0
                )
        )
    }

    private var trailingOrbButton: some View {
        Button {
            HapticService.selection()
            if isSearchActive {
                if let onCancel {
                    onCancel()
                } else {
                    isFocused.wrappedValue = false
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : Motion.safariSnappy) {
                        isSearchActive = false
                        query = ""
                    }
                }
            } else {
                onOpenHistory?()
            }
        } label: {
            Group {
                #if compiler(>=6.2)
                if #available(iOS 18.0, macOS 15.0, *) {
                    Image(systemName: isSearchActive ? "xmark" : "clock.arrow.circlepath")
                        .contentTransition(.symbolEffect(.replace.offUp.byLayer))
                } else {
                    Image(systemName: isSearchActive ? "xmark" : "clock.arrow.circlepath")
                        .contentTransition(.symbolEffect(.replace))
                }
                #else
                Image(systemName: isSearchActive ? "xmark" : "clock.arrow.circlepath")
                    .contentTransition(.symbolEffect(.replace))
                #endif
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(isSearchActive ? KotoTheme.inkPrimary : KotoTheme.aizomeIndigo)
            .frame(width: 42, height: 42)
            .liquidGlassCircle(
                tint: isSearchActive ? nil : KotoTheme.aizomeIndigo.opacity(0.08),
                interactive: true
            )
        }
        .buttonStyle(.tactile)
        .accessibilityLabel(isSearchActive ? "Huỷ tìm kiếm" : "Mở lịch sử tra cứu")
        .help(isSearchActive ? "Huỷ tìm kiếm" : "Lịch sử tra cứu")
    }
}

public struct RomajiConversionPill: View {
    let romaji: String
    let kana: String
    let onTap: () -> Void

    public init(romaji: String, kana: String, onTap: @escaping () -> Void) {
        self.romaji = romaji
        self.kana = kana
        self.onTap = onTap
    }

    public var body: some View {
        Button {
            HapticService.selection()
            onTap()
        } label: {
            HStack(spacing: 5) {
                Text(romaji)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(KotoTheme.inkSecondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(KotoTheme.inkTertiary)
                Text(kana)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .liquidGlassCapsule(tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: true)
        }
        .buttonStyle(.tactile)
        .help("Chuyển sang \(kana)")
    }
}

/// Sleek, single-line morphing Liquid Glass scope bar (`Tất cả | Từ vựng | Hán tự | Ngữ pháp | Ví dụ`)
/// plus optional compact JLPT filter chip.
public struct SearchScopeBar: View {
    @Binding var selectedTab: SearchFilterTab
    let viewModel: SearchViewModel
    @Namespace private var scopeNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(KotoSettingsKeys.showJLPTBadges) private var showJLPTBadges: Bool = false
    @State private var hapticTick = 0

    public init(selectedTab: Binding<SearchFilterTab>, viewModel: SearchViewModel) {
        self._selectedTab = selectedTab
        self.viewModel = viewModel
    }

    public var body: some View {
        let showCounts = viewModel.isQueryActive
        @Bindable var bindableVM = viewModel

        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveGlassContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(SearchFilterTab.allCases) { tab in
                            let isSelected = selectedTab == tab
                            let count = viewModel.resultCount(for: tab)

                            Button {
                                hapticTick += 1
                                HapticService.selection()
                                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy) {
                                    selectedTab = tab
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tab.rawValue)
                                        .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                                        .lineLimit(1)

                                    if showCounts && tab != .all && count > 0 {
                                        Text("\(count)")
                                            .font(.system(size: 10, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .contentTransition(.numericText())
                                            .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkTertiary)
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 1)
                                            .background(
                                                isSelected ? KotoTheme.aizomeSoftSurface : KotoTheme.editorialSubtleSurface,
                                                in: Capsule()
                                            )
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.clear)
                                            .liquidGlassCapsule(
                                                tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                                interactive: true
                                            )
                                            .matchedGeometryEffect(id: "activeScopePill", in: scopeNamespace)
                                            .adaptiveGlassEffectID("activeScopePill", in: scopeNamespace)
                                            .adaptiveGlassTransitionMatchedGeometry()
                                    }
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                    .padding(2)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy, value: selectedTab)

            if showCounts {
                Menu {
                    Button {
                        HapticService.selection()
                        bindableVM.jlptFilter = nil
                    } label: {
                        Label("Tất cả cấp độ", systemImage: viewModel.jlptFilter == nil ? "checkmark" : "circle")
                    }
                    ForEach([5, 4, 3, 2, 1], id: \.self) { lvl in
                        Button {
                            HapticService.selection()
                            bindableVM.jlptFilter = lvl
                        } label: {
                            Label(
                                KotoTheme.studyTierDisplayName(for: lvl, showJLPT: showJLPTBadges),
                                systemImage: viewModel.jlptFilter == lvl ? "checkmark" : "circle"
                            )
                        }
                    }
                } label: {
                    let activeLevel = viewModel.jlptFilter
                    HStack(spacing: 3) {
                        Text(activeLevel.map { KotoTheme.studyTierShortLabel(for: $0, showJLPT: showJLPTBadges) } ?? "Cấp độ")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(activeLevel.map { KotoTheme.jlptColor(for: $0) } ?? KotoTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(
                        activeLevel.map { KotoTheme.jlptColor(for: $0).opacity(0.14) } ?? KotoTheme.editorialSubtleSurface,
                        in: Capsule()
                    )
                }
                .accessibilityLabel("Lọc theo cấp độ tiếng Nhật")
                .transition(.scale(scale: 0.82).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.safariSnappy, value: showCounts)
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: hapticTick)
        #endif
    }
}
