import SwiftUI

#if os(macOS)
private struct MacRowHoverModifier: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(
                isHovered && !isSelected ? KotoTheme.editorialSubtleSurface.opacity(0.65) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .onHover { isHovered = $0 }
    }
}
#endif

/// Shared editorial hairline result row for vocabulary entries.
public struct VocabResultRow: View, Equatable {
    public let entry: VocabEntry
    public let hanViet: String?
    public let isSelected: Bool
    public let isSaved: Bool
    public let hasNote: Bool
    public let compactSingleLine: Bool

    public nonisolated static func == (lhs: VocabResultRow, rhs: VocabResultRow) -> Bool {
        lhs.entry == rhs.entry
            && lhs.hanViet == rhs.hanViet
            && lhs.isSelected == rhs.isSelected
            && lhs.isSaved == rhs.isSaved
            && lhs.hasNote == rhs.hasNote
            && lhs.compactSingleLine == rhs.compactSingleLine
    }

    public init(
        entry: VocabEntry,
        hanViet: String? = nil,
        isSelected: Bool = false,
        isSaved: Bool = false,
        hasNote: Bool = false,
        compactSingleLine: Bool = false
    ) {
        self.entry = entry
        self.hanViet = hanViet
        self.isSelected = isSelected
        self.isSaved = isSaved
        self.hasNote = hasNote
        self.compactSingleLine = compactSingleLine
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.headword)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                        .lineLimit(1)

                    if entry.headword != entry.reading && !entry.reading.isEmpty {
                        Text(entry.reading)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isSaved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    if hasNote {
                        Image(systemName: "note.text")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                    }
                    if let hanViet, !hanViet.isEmpty {
                        HanVietBadge(hanViet)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let jlpt = entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let primaryPOS = POSTagTranslator.translatedUnique(entry.posTags).first {
                        Text(primaryPOS)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(KotoTheme.aizomeSoftSurface, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(compactSingleLine || entry.isEnglishFallback ? entry.compactPrimaryGlossVi : entry.cleanPrimaryGlossVi)
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(compactSingleLine ? 1 : 2)
                        .truncationMode(.tail)

                    if entry.isEnglishFallback {
                        Text("EN")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(KotoTheme.inkTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(KotoTheme.editorialSubtleSurface, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            InlineAudioButton(target: .vocab(entry))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        #if os(macOS)
        .modifier(MacRowHoverModifier(isSelected: isSelected))
        #endif
    }
}

/// Shared editorial hairline result row for Kanji entries.
public struct KanjiResultRow: View, Equatable {
    public let entry: KanjiEntry
    public let isSelected: Bool
    public let isSaved: Bool
    public let hasNote: Bool

    public nonisolated static func == (lhs: KanjiResultRow, rhs: KanjiResultRow) -> Bool {
        lhs.entry == rhs.entry
            && lhs.isSelected == rhs.isSelected
            && lhs.isSaved == rhs.isSaved
            && lhs.hasNote == rhs.hasNote
    }

    public init(
        entry: KanjiEntry,
        isSelected: Bool = false,
        isSaved: Bool = false,
        hasNote: Bool = false
    ) {
        self.entry = entry
        self.isSelected = isSelected
        self.isSaved = isSaved
        self.hasNote = hasNote
    }

    public var body: some View {
        HStack(spacing: 12) {
            Text(entry.literal)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(width: 44, height: 44)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !entry.hanViet.isEmpty {
                        HanVietBadge(entry.hanViet)
                    }
                    if let jlpt = entry.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                    if isSaved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    if hasNote {
                        Image(systemName: "note.text")
                            .font(.system(size: 10))
                            .foregroundStyle(KotoTheme.hanVietAccent)
                    }
                    Spacer(minLength: 4)
                    Text("\(entry.strokeCount) nét")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(KotoTheme.inkTertiary)
                }

                HStack(spacing: 6) {
                    if !entry.onyomi.isEmpty {
                        Text(entry.onyomi.prefix(2).joined(separator: "・"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                            .lineLimit(1)
                    }
                    if !entry.kunyomi.isEmpty {
                        Text(entry.kunyomi.prefix(2).joined(separator: "・"))
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }

                if !entry.meaningVi.isEmpty {
                    Text(VocabEntry.stripEnglishMarker(entry.meaningVi))
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        #if os(macOS)
        .modifier(MacRowHoverModifier(isSelected: isSelected))
        #endif
    }
}

/// Shared editorial hairline result row for Grammar entries.
public struct GrammarResultRow: View, Equatable {
    public let entry: GrammarEntry
    public let isSelected: Bool
    public let isSaved: Bool

    public nonisolated static func == (lhs: GrammarResultRow, rhs: GrammarResultRow) -> Bool {
        lhs.entry == rhs.entry
            && lhs.isSelected == rhs.isSelected
            && lhs.isSaved == rhs.isSaved
    }

    public init(
        entry: GrammarEntry,
        isSelected: Bool = false,
        isSaved: Bool = false
    ) {
        self.entry = entry
        self.isSelected = isSelected
        self.isSaved = isSaved
    }

    public var body: some View {
        GrammarRowContent(entry: entry, isSelected: isSelected, isSaved: isSaved)
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            #if os(macOS)
            .modifier(MacRowHoverModifier(isSelected: isSelected))
            #endif
    }
}

private struct GrammarRowContent: View {
    let entry: GrammarEntry
    let isSelected: Bool
    let isSaved: Bool
    @State private var grammarTranslator = GrammarTranslationService.shared

    var body: some View {
        let _ = grammarTranslator.cacheRevision
        let hasViCache = grammarTranslator.hasCachedTranslation(for: entry.id)

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.pattern)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if hasViCache {
                    Text("VI")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .foregroundStyle(KotoTheme.jlptColor(for: 5))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(KotoTheme.jlptColor(for: 5).opacity(0.14), in: Capsule())
                }
                if isSaved {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                }
                if let jlpt = entry.jlptLabel {
                    JLPTBadge(label: jlpt)
                }
            }

            if !entry.formation.isEmpty {
                Text(entry.formation)
                    .font(.caption.monospaced())
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .lineLimit(1)
            }

            Text(grammarTranslator.preferredShortMeaning(for: entry))
                .font(.subheadline)
                .foregroundStyle(KotoTheme.inkSecondary)
                .lineLimit(2)
        }
    }
}

/// Shared editorial hairline result row for Example sentences.
public struct ExampleResultRow: View, Equatable {
    public let example: ExampleSentence

    public nonisolated static func == (lhs: ExampleResultRow, rhs: ExampleResultRow) -> Bool {
        lhs.example == rhs.example
    }

    public init(example: ExampleSentence) {
        self.example = example
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(KotoTheme.aizomeIndigo.opacity(0.45))
                .frame(width: 2.5)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 4) {
                Text(example.jpText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KotoTheme.inkPrimary)
                Text(example.viText)
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }

            Spacer(minLength: 4)

            InlineAudioButton(target: .sentence(example.jpText))
        }
        .padding(.vertical, 8)
    }
}
