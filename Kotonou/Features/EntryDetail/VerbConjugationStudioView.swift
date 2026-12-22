import SwiftUI

/// Interactive Anchored-Stem Verb & Adjective Conjugation Studio:
/// keeps `form.stem` rock-steady while `form.ending` (and synchronized reading ending) morphs smoothly
/// via adaptive 120Hz/60Hz springs, paired with a quick-switcher pill strip and expandable full table.
public struct VerbConjugationStudioView: View {
    public let entry: VocabEntry
    public let conjugations: [ConjugationForm]
    @Binding public var isExpanded: Bool

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedFormID: String = ""
    @Namespace private var pillNamespace

    public init(
        entry: VocabEntry,
        conjugations: [ConjugationForm],
        isExpanded: Binding<Bool>
    ) {
        self.entry = entry
        self.conjugations = conjugations
        self._isExpanded = isExpanded
        self._selectedFormID = State(initialValue: conjugations.first?.id ?? "")
    }

    private var selectedForm: ConjugationForm? {
        conjugations.first(where: { $0.id == selectedFormID }) ?? conjugations.first
    }

    private var wordClassBadge: String {
        if let first = conjugations.first, !first.classBadgeVi.isEmpty {
            return first.classBadgeVi
        }
        if let wc = ConjugationEngine.detectWordClass(
            headword: entry.headword,
            reading: entry.reading,
            posTags: entry.posTags
        ) {
            return ConjugationEngine.classBadgeVi(for: wc)
        }
        return "Chia thể"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader("Biến thể & Chia thể", systemImage: "wand.and.stars", trailingText: "\(conjugations.count) dạng")

            if let active = selectedForm {
                quickSwitcherStrip(active: active)
                spotlightStage(active: active)
            }

            expandTableToggle

            if isExpanded {
                expandedTable
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .onChange(of: entry.id) { _, _ in
            selectedFormID = conjugations.first?.id ?? ""
        }
    }

    // MARK: - Quick-Switcher Pill Strip

    private func quickSwitcherStrip(active: ConjugationForm) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(conjugations) { form in
                            let isSelected = form.id == active.id
                            Button {
                                selectForm(form, proxy: proxy)
                            } label: {
                                Text(form.shortPillLabel)
                                    .font(.caption.weight(isSelected ? .bold : .semibold))
                                    .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background {
                                        if isSelected {
                                            Capsule()
                                                .fill(Color.clear)
                                                .liquidGlassPill(
                                                    tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                                    interactive: true
                                                )
                                                .adaptiveGlassEffectID("activeConjugationPill", in: pillNamespace)
                                        } else {
                                            Capsule()
                                                .fill(KotoTheme.editorialSubtleSurface)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .id(form.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Anchored-Stem Typographic Stage

    private func spotlightStage(active: ConjugationForm) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(wordClassBadge)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(KotoTheme.editorialSubtleSurface, in: Capsule())

                if let shift = active.godanShiftLabel, !shift.isEmpty {
                    Text(shift)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(KotoTheme.hanVietAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(KotoTheme.hanVietSoftSurface, in: Capsule())
                        .id("shift-\(active.id)")
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                }

                Spacer(minLength: 4)

                Button {
                    HapticService.selection()
                    ClipboardHelper.copy(active.surface)
                    dependencies.islandToastManager.show("Đã chép", icon: "doc.on.doc", accent: .success)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .frame(width: 30, height: 30)
                        .background(KotoTheme.editorialSubtleSurface, in: Circle())
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Chép \(active.surface)")

                InlineAudioButton(target: .word(active.reading))
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if !active.stem.isEmpty {
                        Text(active.stem)
                            .font(KotoTheme.minchoFont(size: 34, weight: .bold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                    }
                    Text(active.ending)
                        .font(KotoTheme.minchoFont(size: 34, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .id("end-\(active.id)")
                        .transition(endingMorphTransition)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.72)

                if active.reading != active.surface && !active.reading.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        if !active.readingStem.isEmpty {
                            Text(active.readingStem)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        Text(active.readingEnding)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo.opacity(0.88))
                            .id("rend-\(active.id)")
                            .transition(endingMorphTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .clipped()

            HStack(spacing: 6) {
                Text(active.labelVi)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                Text("(\(active.formNameJp))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(KotoTheme.inkTertiary)
            }

            if !active.usageHintVi.isEmpty {
                Text(active.usageHintVi)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .nintendoCard(cornerRadius: 18)
    }

    private var endingMorphTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .offset(y: 9)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.94, anchor: .leading)),
            removal: .offset(y: -8)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.96, anchor: .leading))
        )
    }

    // MARK: - Expandable Full Table

    private var expandTableToggle: some View {
        Button {
            HapticService.selection()
            withAnimation(Motion.adaptiveSmooth(reduceMotion: reduceMotion)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "tablecells.badge.ellipsis")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                Text(isExpanded ? "Thu gọn bảng chia thể" : "Xem tất cả \(conjugations.count) thể")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                Spacer()
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(KotoTheme.inkTertiary)
            }
            .padding(12)
            .nintendoCard(cornerRadius: 14)
        }
        .buttonStyle(.plain)
    }

    private var expandedTable: some View {
        VStack(spacing: 0) {
            ForEach(Array(conjugations.enumerated()), id: \.element.id) { idx, form in
                let isSelected = form.id == selectedForm?.id
                Button {
                    HapticService.selection()
                    withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
                        selectedFormID = form.id
                    }
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(form.labelVi)
                                .font(.caption.weight(isSelected ? .bold : .semibold))
                                .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            Text(form.formNameJp)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(KotoTheme.inkTertiary)
                        }
                        .frame(width: 118, alignment: .leading)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 0) {
                                if !form.stem.isEmpty {
                                    Text(form.stem)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(KotoTheme.inkPrimary)
                                }
                                Text(form.ending)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(KotoTheme.aizomeIndigo)
                            }
                            if form.reading != form.surface {
                                Text(form.reading)
                                    .font(.caption2)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        InlineAudioButton(target: .word(form.reading))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(isSelected ? KotoTheme.aizomeSoftSurface.opacity(0.6) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if idx < conjugations.count - 1 {
                    Divider().overlay(KotoTheme.editorialSeparator)
                }
            }
        }
        .nintendoCard(cornerRadius: 16)
    }

    private func selectForm(_ form: ConjugationForm, proxy: ScrollViewProxy) {
        guard form.id != selectedFormID else { return }
        HapticService.selection()
        withAnimation(Motion.adaptiveQuick(reduceMotion: reduceMotion)) {
            selectedFormID = form.id
            proxy.scrollTo(form.id, anchor: .center)
        }
    }
}
