import SwiftUI

/// Floating Liquid Glass search bar with automatic Japanese/Vietnamese script detection,
/// live Romaji-to-Kana pill, inline Clear, Handwriting, OCR, and Voice triggers.
public struct SearchBarView: View {
    @Binding var query: String
    let liveKanaPreview: String?
    var liveRomajiPreview: (romaji: String, kana: String)? = nil
    let isSearching: Bool
    let isListeningVoice: Bool
    var isHandwritingActive: Bool = false
    var isFocused: FocusState<Bool>.Binding
    var showCancelButton: Bool = false
    var onSubmitSearch: () -> Void
    var onApplyKanaConversion: (() -> Void)? = nil
    var onOpenHandwriting: () -> Void
    var onRequestKeyboardFromHandwriting: (() -> Void)? = nil
    var onOpenOCR: () -> Void
    var onToggleVoice: () -> Void
    var onCancel: (() -> Void)?

    public init(
        query: Binding<String>,
        liveKanaPreview: String?,
        liveRomajiPreview: (romaji: String, kana: String)? = nil,
        isSearching: Bool,
        isListeningVoice: Bool = false,
        isHandwritingActive: Bool = false,
        isFocused: FocusState<Bool>.Binding,
        showCancelButton: Bool = false,
        onSubmitSearch: @escaping () -> Void = {},
        onApplyKanaConversion: (() -> Void)? = nil,
        onOpenHandwriting: @escaping () -> Void = {},
        onRequestKeyboardFromHandwriting: (() -> Void)? = nil,
        onOpenOCR: @escaping () -> Void = {},
        onToggleVoice: @escaping () -> Void = {},
        onCancel: (() -> Void)? = nil
    ) {
        self._query = query
        self.liveKanaPreview = liveKanaPreview
        self.liveRomajiPreview = liveRomajiPreview
        self.isSearching = isSearching
        self.isListeningVoice = isListeningVoice
        self.isHandwritingActive = isHandwritingActive
        self.isFocused = isFocused
        self.showCancelButton = showCancelButton
        self.onSubmitSearch = onSubmitSearch
        self.onApplyKanaConversion = onApplyKanaConversion
        self.onOpenHandwriting = onOpenHandwriting
        self.onRequestKeyboardFromHandwriting = onRequestKeyboardFromHandwriting
        self.onOpenOCR = onOpenOCR
        self.onToggleVoice = onToggleVoice
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isFocused.wrappedValue ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)

                    ZStack(alignment: .leading) {
                        TextField("Tra Kanji, Kana, Romaji, Tiếng Việt...", text: $query)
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
                    }

                    if !query.isEmpty {
                        Button {
                            HapticService.selection()
                            query = ""
                            if !isHandwritingActive {
                                isFocused.wrappedValue = true
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Xoá tìm kiếm")
                    }

                    Rectangle()
                        .fill(KotoTheme.editorialSeparator)
                        .frame(width: 1, height: 18)

                    HStack(spacing: 10) {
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
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .liquidGlassCapsule(interactive: false)

                if showCancelButton, let onCancel {
                    Button("Huỷ") {
                        HapticService.selection()
                        onCancel()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .buttonStyle(.plain)
                }
            }

            if let pair = liveRomajiPreview {
                RomajiConversionPill(romaji: pair.romaji, kana: pair.kana) {
                    if let onApplyKanaConversion {
                        onApplyKanaConversion()
                    } else {
                        query = pair.kana
                    }
                }
                .padding(.leading, 4)
            } else if let liveKanaPreview {
                RomajiConversionPill(romaji: query, kana: liveKanaPreview) {
                    if let onApplyKanaConversion {
                        onApplyKanaConversion()
                    } else {
                        query = liveKanaPreview
                    }
                }
                .padding(.leading, 4)
            }
        }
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
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(KotoTheme.aizomeSoftSurface, in: Capsule())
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
                                withAnimation(reduceMotion ? nil : Motion.glassMorph) {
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
                                            .adaptiveGlassEffectID("activeScopePill", in: scopeNamespace)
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

            if showCounts {
                Menu {
                    Button {
                        HapticService.selection()
                        bindableVM.jlptFilter = nil
                    } label: {
                        Label("Tất cả JLPT", systemImage: viewModel.jlptFilter == nil ? "checkmark" : "circle")
                    }
                    ForEach([5, 4, 3, 2, 1], id: \.self) { lvl in
                        Button {
                            HapticService.selection()
                            bindableVM.jlptFilter = lvl
                        } label: {
                            Label("JLPT N\(lvl)", systemImage: viewModel.jlptFilter == lvl ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    let activeLevel = viewModel.jlptFilter
                    HStack(spacing: 3) {
                        Text(activeLevel.map { "N\($0)" } ?? "JLPT")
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
                .accessibilityLabel("Lọc theo cấp độ JLPT")
            }
        }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: hapticTick)
        #endif
    }
}
