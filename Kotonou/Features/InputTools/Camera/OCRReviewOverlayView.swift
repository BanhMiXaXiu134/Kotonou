import SwiftUI

/// Post-capture Live Text selection overlay with pixel-accurate `aspectFit` highlight boxes,
/// `Chọn tất cả`, quick token lookup preview, and bottom action bar (`Dịch câu` | `Tra từ` | `Chụp lại`).
public struct OCRReviewOverlayView: View {
    public let previewImage: Image
    public let previewPixelSize: CGSize
    public let ocrResult: OCRResult?
    public let isProcessing: Bool
    @Binding public var selectedObservationIDs: Set<Int>
    @Binding public var composerText: String
    @Binding public var selectedToken: String?
    public let onLookupWord: (String) -> Void
    public let onTranslateText: ((String) -> Void)?
    public let onRetake: () -> Void
    public let onClose: () -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var quickVocabPreview: VocabEntry?
    @State private var quickKanjiPreview: KanjiEntry?
    @State private var isLoadingQuickPreview = false

    public init(
        previewImage: Image,
        previewPixelSize: CGSize,
        ocrResult: OCRResult?,
        isProcessing: Bool,
        selectedObservationIDs: Binding<Set<Int>>,
        composerText: Binding<String>,
        selectedToken: Binding<String?>,
        onLookupWord: @escaping (String) -> Void,
        onTranslateText: ((String) -> Void)?,
        onRetake: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.previewImage = previewImage
        self.previewPixelSize = previewPixelSize
        self.ocrResult = ocrResult
        self.isProcessing = isProcessing
        self._selectedObservationIDs = selectedObservationIDs
        self._composerText = composerText
        self._selectedToken = selectedToken
        self.onLookupWord = onLookupWord
        self.onTranslateText = onTranslateText
        self.onRetake = onRetake
        self.onClose = onClose
    }

    private var activeTokens: [String] {
        guard let result = ocrResult else { return [] }
        if selectedObservationIDs.isEmpty { return result.wordTokens }
        var seen = Set<String>()
        var out: [String] = []
        for obs in result.observations where selectedObservationIDs.contains(obs.id) {
            for t in obs.tokens where seen.insert(t).inserted {
                out.append(t)
            }
        }
        return out
    }

    private var activeText: String {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return ocrResult?.fullText ?? ""
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            // Captured photo + pixel-accurate Live Text highlight boxes
            GeometryReader { geo in
                let fitted = aspectFitRect(imageSize: previewPixelSize, inside: geo.size)
                ZStack(alignment: .topLeading) {
                    previewImage
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)

                    if let observations = ocrResult?.observations, fitted.width > 0, fitted.height > 0 {
                        ForEach(observations) { obs in
                            let rect = visionRect(obs.boundingBox, inFittedImageRect: fitted)
                            let isSelected = selectedObservationIDs.contains(obs.id)
                            Button {
                                HapticService.selection()
                                withAnimation(reduceMotion ? nil : Motion.snappy) {
                                    if isSelected {
                                        selectedObservationIDs.remove(obs.id)
                                    } else {
                                        selectedObservationIDs.insert(obs.id)
                                    }
                                    syncComposerFromSelection()
                                    if !isSelected, let tok = obs.tokens.first {
                                        selectedToken = tok
                                    }
                                }
                            } label: {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? KotoTheme.aizomeIndigo.opacity(0.28) : Color.white.opacity(0.16))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? Color.yellow : Color.white.opacity(0.65),
                                                lineWidth: isSelected ? 2.0 : 1.0
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .frame(width: max(16, rect.width), height: max(16, rect.height))
                            .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                }
            }
            .padding(.bottom, 210)

            // Top Floating HUD (Select All / Close)
            VStack {
                AdaptiveGlassContainer(spacing: 8) {
                    HStack {
                        if let result = ocrResult, !result.observations.isEmpty {
                            Button {
                                HapticService.selection()
                                if selectedObservationIDs.count == result.observations.count {
                                    selectedObservationIDs = []
                                } else {
                                    selectedObservationIDs = Set(result.observations.map(\.id))
                                }
                                syncComposerFromSelection()
                            } label: {
                                Text(selectedObservationIDs.count == result.observations.count ? "Bỏ chọn" : "Chọn tất cả")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .liquidGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.tactile)
                        }

                        Spacer()

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .liquidGlassCircle(interactive: true)
                        }
                        .buttonStyle(.tactile)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                Spacer()
            }

            // Bottom Frosted Selection & Action Tray
            VStack(alignment: .leading, spacing: 10) {
                if isProcessing {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("Đang nhận diện văn bản...")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
                } else if ocrResult?.fullText.isEmpty == true {
                    Text("Không phát hiện chữ tiếng Nhật trong ảnh.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else {
                    if let tok = selectedToken {
                        quickPreviewBanner(for: tok)
                    }

                    if !activeTokens.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(activeTokens, id: \.self) { token in
                                    let isSel = selectedToken == token
                                    Button {
                                        HapticService.selection()
                                        selectedToken = token
                                    } label: {
                                        Text(token)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(isSel ? .black : .white)
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 6)
                                            .background(isSel ? Color.yellow : Color.white.opacity(0.18), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                // Bottom 3-Action Bar: Dịch câu | Tra từ | Chụp lại
                AdaptiveGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            HapticService.selection()
                            onRetake()
                        } label: {
                            Label("Chụp lại", systemImage: "camera.rotate")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .liquidGlassPill(interactive: true)
                        }
                        .buttonStyle(.tactile)

                        let lookupTarget = selectedToken ?? activeTokens.first ?? activeText
                        Button {
                            guard !lookupTarget.isEmpty else { return }
                            HapticService.impact(.light)
                            onLookupWord(lookupTarget)
                        } label: {
                            Label("Tra từ", systemImage: "magnifyingglass")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.yellow.opacity(0.92), in: Capsule())
                                .liquidGlassPill(tint: .yellow, interactive: true)
                        }
                        .buttonStyle(.tactile)
                        .disabled(lookupTarget.isEmpty)

                        if let onTranslateText {
                            Button {
                                guard !activeText.isEmpty else { return }
                                HapticService.impact(.light)
                                onTranslateText(activeText)
                            } label: {
                                Label("Dịch câu", systemImage: "character.bubble.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(KotoTheme.aizomeIndigo.opacity(0.9), in: Capsule())
                                    .liquidGlassPill(tint: KotoTheme.aizomeIndigo, interactive: true)
                            }
                            .buttonStyle(.tactile)
                            .disabled(activeText.isEmpty)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .liquidGlassCard(cornerRadius: 24, interactive: false)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .task(id: selectedToken) {
            await loadQuickTokenPreview()
        }
    }

    @ViewBuilder
    private func quickPreviewBanner(for token: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(quickVocabPreview?.headword ?? quickKanjiPreview?.literal ?? token)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    if let rd = quickVocabPreview?.reading, !rd.isEmpty, rd != quickVocabPreview?.headword {
                        Text(rd)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    if let hv = quickVocabPreview?.hanViet ?? quickKanjiPreview?.hanViet, !hv.isEmpty {
                        HanVietBadge(hv)
                    }
                }
                if isLoadingQuickPreview {
                    ProgressView().controlSize(.mini).tint(.white)
                } else if let vocab = quickVocabPreview {
                    Text(vocab.cleanPrimaryGlossVi)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                } else if let kanji = quickKanjiPreview {
                    Text(kanji.cleanMeaningVi)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer()
            InlineAudioButton(target: .word(quickVocabPreview?.reading ?? token))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func syncComposerFromSelection() {
        guard let result = ocrResult else {
            composerText = ""
            return
        }
        composerText = result.observations
            .filter { selectedObservationIDs.contains($0.id) }
            .map(\.text)
            .joined(separator: "\n")
    }

    private func loadQuickTokenPreview() async {
        quickVocabPreview = nil
        quickKanjiPreview = nil
        guard let token = selectedToken, !token.isEmpty, let db = dependencies.database else { return }
        isLoadingQuickPreview = true
        let vocab = try? await db.searchVocab(query: token, limit: 1).first
        let kanji = (vocab == nil) ? (try? await db.searchKanji(query: token, limit: 1).first) : nil
        if selectedToken == token {
            quickVocabPreview = vocab
            quickKanjiPreview = kanji
            isLoadingQuickPreview = false
        }
    }

    private func aspectFitRect(imageSize: CGSize, inside containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (containerSize.width - w) * 0.5, y: (containerSize.height - h) * 0.5, width: w, height: h)
    }

    private func visionRect(_ box: CGRect, inFittedImageRect fitted: CGRect) -> CGRect {
        CGRect(
            x: fitted.minX + box.minX * fitted.width,
            y: fitted.minY + (1.0 - box.maxY) * fitted.height,
            width: box.width * fitted.width,
            height: box.height * fitted.height
        )
    }
}
