import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import PhotosUI
import UIKit
#endif

private enum CameraScanMode: String, CaseIterable, Identifiable {
    case live = "QUÉT NHANH"
    case photo = "CHỤP DỊCH"
    var id: String { rawValue }
}

/// Cross-platform Japanese Camera & Photo OCR Scanner:
/// - iOS: True Apple native Camera layout (`#000000` bars, circular flash left, `✕` right, Apple yellow tap-to-focus
///   reticle + vertical exposure `sun.max.fill` slider, `0.5×`/`1×`/`2×` circular lens discs, tracked mode selector,
///   `48×48` PhotosPicker + iconic `66pt/76pt` Apple shutter + Live Text toggle, and `OCRReviewOverlayView`).
/// - macOS: Clipboard paste (`NSPasteboard`) & file picker (`NSOpenPanel`) scanner.
public struct OCRScannerView: View {
    public let onSelectWord: (String) -> Void
    public var onTranslateText: ((String) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewImage: Image?
    @State private var previewPixelSize: CGSize = .zero
    @State private var ocrResult: OCRResult?
    @State private var selectedObservationIDs: Set<Int> = []
    @State private var composerText: String = ""
    @State private var selectedToken: String?
    @State private var isProcessing = false
    @State private var errorMessage: String?

    #if os(iOS)
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var cameraController = CameraSessionController()
    @State private var scanMode: CameraScanMode = .photo
    @State private var isLiveTextEnabled = true
    @State private var focusPoint: CGPoint?
    @State private var focusScale: CGFloat = 1.32
    @State private var exposureFadeTask: Task<Void, Never>?
    @State private var showShutterFlash = false
    @State private var shutterPressed = false
    @Namespace private var lensNamespace
    @Namespace private var scanModeNamespace
    #endif

    #if os(macOS)
    @State private var quickVocabPreview: VocabEntry?
    @State private var quickKanjiPreview: KanjiEntry?
    @State private var isLoadingQuickPreview = false
    #endif

    public init(
        onSelectWord: @escaping (String) -> Void,
        onTranslateText: ((String) -> Void)? = nil
    ) {
        self.onSelectWord = onSelectWord
        self.onTranslateText = onTranslateText
    }

    public var body: some View {
        #if os(iOS)
        iosScannerBody
        #else
        macScannerBody
        #endif
    }

    // MARK: - iOS Apple Native Camera UI

    #if os(iOS)
    private var iosScannerBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let previewImage {
                OCRReviewOverlayView(
                    previewImage: previewImage,
                    previewPixelSize: previewPixelSize,
                    ocrResult: ocrResult,
                    isProcessing: isProcessing,
                    selectedObservationIDs: $selectedObservationIDs,
                    composerText: $composerText,
                    selectedToken: $selectedToken,
                    onLookupWord: { word in
                        onSelectWord(word)
                        dismiss()
                    },
                    onTranslateText: onTranslateText.map { cb in
                        { txt in
                            cb(txt)
                            dismiss()
                        }
                    },
                    onRetake: resetToCamera,
                    onClose: { dismiss() }
                )
            } else {
                liveCameraBody
            }
        }
        .statusBarHidden(true)
        .task {
            await cameraController.requestAndConfigure { frameCGImage in
                Task { @MainActor in
                    guard previewImage == nil, scanMode == .live || isLiveTextEnabled else { return }
                    guard !isProcessing else { return }
                    await runLiveScanOCR(on: frameCGImage)
                }
            }
        }
        .onDisappear {
            cameraController.stop()
        }
        .onChange(of: scanMode) { _, newMode in
            cameraController.setLiveScanEnabled(newMode == .live)
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPhotoPickerItem(newItem) }
        }
    }

    private var liveCameraBody: some View {
        VStack(spacing: 0) {
            // Top #000000 Camera Bar
            AdaptiveGlassContainer(spacing: 8) {
                HStack {
                    if cameraController.hasTorch {
                        Button {
                            HapticService.selection()
                            cameraController.toggleTorch()
                        } label: {
                            Image(systemName: cameraController.isTorchOn ? "bolt.fill" : "bolt.slash.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(cameraController.isTorchOn ? .yellow : .white)
                                .frame(width: 38, height: 38)
                                .liquidGlassCircle(tint: cameraController.isTorchOn ? .yellow : nil, interactive: true)
                        }
                        .buttonStyle(.tactile)
                        .accessibilityLabel("Đèn flash")
                    } else {
                        Color.clear.frame(width: 38, height: 38)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(scanMode == .live ? Color.yellow : Color.green)
                            .frame(width: 7, height: 7)
                        Text(scanMode == .live ? "Đang quét chữ Nhật" : "Hướng vào chữ tiếng Nhật")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlassCapsule(interactive: false)

                    Spacer()

                    Button {
                        HapticService.selection()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("Đóng camera")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(Color.black)

            // Center Full-Bleed Viewfinder
            GeometryReader { geo in
                ZStack {
                    if cameraController.authorizationState == .authorized {
                        CameraPreviewRepresentable(
                            session: cameraController.session,
                            onPinchZoom: { scale in cameraController.updateZoom(multiplier: scale) },
                            onPinchEnded: { cameraController.commitZoomGesture() },
                            onTapFocus: { devicePt, viewPt in
                                triggerTapToFocus(devicePoint: devicePt, viewPoint: viewPt)
                            }
                        )
                    } else {
                        cameraUnavailableView
                    }

                    // Live-scan highlighted word pill overlay
                    if scanMode == .live, let obs = ocrResult?.observations, !obs.isEmpty {
                        liveScanPills(observations: obs, containerSize: geo.size)
                    }

                    // Apple Yellow Tap-to-Focus Reticle + Vertical Sun Exposure Slider
                    if let pt = focusPoint {
                        HStack(spacing: 12) {
                            Rectangle()
                                .strokeBorder(Color.yellow, lineWidth: 1.5)
                                .frame(width: 74, height: 74)
                                .scaleEffect(focusScale)

                            VStack(spacing: 6) {
                                Image(systemName: "sun.max.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.yellow)
                                Slider(
                                    value: Binding(
                                        get: { Double(cameraController.exposureBias) },
                                        set: { val in
                                            cameraController.setExposureBias(Float(val))
                                            scheduleExposureFade()
                                        }
                                    ),
                                    in: -2.0...2.0
                                )
                                .tint(.yellow)
                                .frame(width: 96)
                                .rotationEffect(.degrees(-90))
                                .frame(width: 24, height: 96)
                            }
                        }
                        .position(
                            x: min(max(60, pt.x + 14), geo.size.width - 60),
                            y: min(max(60, pt.y), geo.size.height - 60)
                        )
                    }

                    if showShutterFlash {
                        Color.white.opacity(0.65).allowsHitTesting(false)
                    }

                    // Bottom Floating Circular Lens Switcher (0.5x · 1x · 2x)
                    if cameraController.authorizationState == .authorized {
                        let activePreset = cameraController.availableZoomPresets.min {
                            abs($0 - cameraController.displayZoomFactor) < abs($1 - cameraController.displayZoomFactor)
                        }
                        VStack {
                            Spacer()
                            AdaptiveGlassContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(cameraController.availableZoomPresets, id: \.self) { preset in
                                        let isActive = activePreset == preset
                                        Button {
                                            HapticService.selection()
                                            withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                                                cameraController.setDisplayZoom(factor: preset)
                                            }
                                        } label: {
                                            Text(preset == 0.5 ? ".5" : "\(Int(preset))×")
                                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                                .foregroundStyle(isActive ? .yellow : .white)
                                                .frame(width: 30, height: 30)
                                                .background {
                                                    if isActive {
                                                        Circle()
                                                            .fill(Color.black.opacity(0.35))
                                                            .liquidGlassCircle(tint: .yellow, interactive: true)
                                                            .adaptiveGlassEffectID("activeLens", in: lensNamespace)
                                                    } else {
                                                        Circle()
                                                            .fill(Color.black.opacity(0.45))
                                                    }
                                                }
                                                .scaleEffect(isActive ? 1.1 : 1.0)
                                        }
                                        .buttonStyle(.tactile)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(interactive: false)
                            }
                            .animation(reduceMotion ? nil : Motion.glassMorph, value: activePreset)
                            .padding(.bottom, 12)
                        }
                    }
                }
            }

            // Bottom #000000 Apple Camera Deck
            VStack(spacing: 14) {
                // Uppercase Tracked Mode Selector (QUÉT NHANH · CHỤP DỊCH)
                AdaptiveGlassContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(CameraScanMode.allCases) { mode in
                            let active = scanMode == mode
                            Button {
                                HapticService.selection()
                                withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                                    scanMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                                    .tracking(0.9)
                                    .foregroundStyle(active ? .yellow : .white.opacity(0.68))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background {
                                        if active {
                                            Capsule()
                                                .fill(Color.clear)
                                                .liquidGlassCapsule(tint: .yellow.opacity(0.28), interactive: true)
                                                .adaptiveGlassEffectID("activeCameraMode", in: scanModeNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                    .padding(3)
                    .liquidGlassCapsule(interactive: false)
                }
                .animation(reduceMotion ? nil : Motion.glassMorph, value: scanMode)
                .padding(.top, 10)

                // 3-Control Shutter Dock
                HStack {
                    // Left 48x48 rounded-square PhotosPicker
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                                .frame(width: 48, height: 48)
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn ảnh từ thư viện")

                    Spacer()

                    // Center Iconic Apple Shutter (66pt pure white disc inside 76pt outer ring with 3pt gap)
                    Button {
                        HapticService.impact(.medium)
                        withAnimation(.spring(response: 0.16, dampingFraction: 0.6)) {
                            shutterPressed = true
                            showShutterFlash = true
                        }
                        Task {
                            try? await Task.sleep(for: .milliseconds(110))
                            shutterPressed = false
                            showShutterFlash = false
                        }
                        capturePhotoAndScan()
                    } label: {
                        ZStack {
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 3.5)
                                .frame(width: 76, height: 76)
                            Circle()
                                .fill(Color.white)
                                .frame(width: 66, height: 66)
                                .scaleEffect(shutterPressed ? 0.88 : 1.0)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(cameraController.authorizationState != .authorized || isProcessing)
                    .accessibilityLabel("Chụp ảnh quét chữ")

                    Spacer()

                    // Right Circular Live Text Toggle
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            isLiveTextEnabled.toggle()
                            scanMode = isLiveTextEnabled ? .live : .photo
                        }
                    } label: {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(scanMode == .live ? .yellow : .white)
                            .frame(width: 48, height: 48)
                            .liquidGlassCircle(tint: scanMode == .live ? .yellow : nil, interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("Chế độ quét trực tiếp")
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            }
            .background(Color.black)
        }
    }

    @ViewBuilder
    private func liveScanPills(observations: [OCRTextObservation], containerSize: CGSize) -> some View {
        VStack {
            Spacer()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(observations.flatMap(\.tokens).prefix(10), id: \.self) { tok in
                        Button {
                            HapticService.selection()
                            onSelectWord(tok)
                            dismiss()
                        } label: {
                            Text(tok)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color.yellow, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 54)
        }
    }

    private var cameraUnavailableView: some View {
        VStack(spacing: 14) {
            Image(systemName: cameraController.authorizationState == .denied ? "camera.fill.badge.ellipsis" : "camera.metering.unknown")
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.7))
            Text(cameraController.authorizationState == .denied
                 ? "Kotonou cần quyền truy cập Camera để quét chữ Nhật."
                 : "Thiết bị hiện không có Camera khả dụng. Hãy chọn ảnh từ thư viện bên dưới.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if cameraController.authorizationState == .denied,
               let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Mở Cài đặt") {
                    openURL(url)
                }
                .buttonStyle(.nintendoKeycap(color: .yellow, foreground: .black))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func triggerTapToFocus(devicePoint: CGPoint, viewPoint: CGPoint) {
        HapticService.selection()
        cameraController.focus(at: devicePoint)
        focusPoint = viewPoint
        focusScale = 1.32
        withAnimation(.easeOut(duration: 0.18)) {
            focusScale = 1.0
        }
        scheduleExposureFade()
    }

    private func scheduleExposureFade() {
        exposureFadeTask?.cancel()
        exposureFadeTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                focusPoint = nil
            }
        }
    }

    private func resetToCamera() {
        previewImage = nil
        ocrResult = nil
        selectedObservationIDs = []
        composerText = ""
        selectedToken = nil
        cameraController.resumeIfAuthorized()
    }

    private func loadPhotoPickerItem(_ item: PhotosPickerItem) async {
        errorMessage = nil
        if let data = try? await item.loadTransferable(type: Data.self),
           let uiImage = UIImage(data: data) {
            processUIImage(uiImage)
        }
    }

    private func capturePhotoAndScan() {
        errorMessage = nil
        isProcessing = true
        cameraController.capturePhoto { result in
            Task { @MainActor in
                switch result {
                case .success(let uiImage):
                    processUIImage(uiImage)
                case .failure(let error):
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func processUIImage(_ rawImage: UIImage) {
        let upright = rawImage.normalizedUpright(maxDimension: 2048)
        selectedObservationIDs = []
        composerText = ""
        selectedToken = nil
        previewImage = Image(uiImage: upright)
        guard let cgImage = upright.cgImage else {
            isProcessing = false
            errorMessage = "Không đọc được dữ liệu ảnh."
            return
        }
        previewPixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        cameraController.pause()
        runOCR(on: cgImage)
    }

    private func runLiveScanOCR(on cgImage: CGImage) async {
        isProcessing = true
        let service = dependencies.ocrService
        if let result = try? await service.recognizeJapaneseText(in: cgImage, orientation: .right),
           previewImage == nil {
            ocrResult = result
        }
        isProcessing = false
    }
    #endif

    // MARK: - macOS Scanner Body

    #if os(macOS)
    private var macScannerBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label("Dán từ Clipboard", systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white))

                        Button {
                            openImageFilePanel()
                        } label: {
                            Label("Chọn ảnh...", systemImage: "photo.on.rectangle")
                                .font(.subheadline.weight(.bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.nintendoKeycap(color: KotoTheme.editorialSurface, foreground: KotoTheme.inkPrimary))
                    }

                    if let previewImage {
                        previewImage
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 280)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .nintendoCard(cornerRadius: 16)
                    }

                    if isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Đang nhận diện văn bản tiếng Nhật...")
                                .font(.subheadline)
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        .padding(14)
                        .nintendoCard(cornerRadius: 14)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.hanVietAccent)
                            .padding(12)
                            .nintendoCard(cornerRadius: 12)
                    }

                    if let ocrResult, !ocrResult.fullText.isEmpty {
                        macResultSection(ocrResult)
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
            .background(AmbientCanvasView())
            .navigationTitle("Quét chữ tiếng Nhật (OCR)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .frame(minWidth: 500, minHeight: 520)
        .task(id: selectedToken) {
            await loadQuickTokenPreviewMac()
        }
    }

    @ViewBuilder
    private func macResultSection(_ result: OCRResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let tok = selectedToken {
                HStack {
                    Text(quickVocabPreview?.headword ?? quickKanjiPreview?.literal ?? tok)
                        .font(.title3.bold())
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    Spacer()
                    InlineAudioButton(target: .word(quickVocabPreview?.reading ?? tok))
                    Button("Tra chi tiết") {
                        onSelectWord(tok)
                        dismiss()
                    }
                    .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white))
                }
                .padding(12)
                .nintendoCard(cornerRadius: 14)
            }

            FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(result.wordTokens, id: \.self) { token in
                    Button {
                        selectedToken = token
                    } label: {
                        Text(token)
                            .font(.body.weight(.medium))
                            .foregroundStyle(selectedToken == token ? .white : KotoTheme.aizomeIndigo)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selectedToken == token ? KotoTheme.aizomeIndigo : KotoTheme.aizomeSoftSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let onTranslateText {
                Button {
                    onTranslateText(result.fullText)
                    dismiss()
                } label: {
                    Label("Dịch đoạn văn này", systemImage: "character.bubble.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white))
            }
        }
    }

    private func loadQuickTokenPreviewMac() async {
        quickVocabPreview = nil
        quickKanjiPreview = nil
        guard let token = selectedToken, !token.isEmpty, let db = dependencies.database else { return }
        isLoadingQuickPreview = true
        quickVocabPreview = try? await db.searchVocab(query: token, limit: 1).first
        if quickVocabPreview == nil {
            quickKanjiPreview = try? await db.searchKanji(query: token, limit: 1).first
        }
        isLoadingQuickPreview = false
    }

    private func pasteFromClipboard() {
        errorMessage = nil
        selectedObservationIDs = []
        selectedToken = nil
        let pb = NSPasteboard.general
        if let image = NSImage(pasteboard: pb),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            previewImage = Image(nsImage: image)
            previewPixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            runOCR(on: cgImage)
        } else {
            errorMessage = "Clipboard hiện không chứa hình ảnh."
        }
    }

    private func openImageFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK,
           let url = panel.url,
           let nsImage = NSImage(contentsOf: url),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            errorMessage = nil
            selectedObservationIDs = []
            selectedToken = nil
            previewImage = Image(nsImage: nsImage)
            previewPixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            runOCR(on: cgImage)
        }
    }
    #endif

    private func runOCR(on cgImage: CGImage) {
        isProcessing = true
        errorMessage = nil
        ocrResult = nil
        let service = dependencies.ocrService
        Task {
            do {
                let result = try await service.recognizeJapaneseText(in: cgImage, orientation: .up)
                ocrResult = result
                selectedObservationIDs = Set(result.observations.map(\.id))
                composerText = result.fullText
                selectedToken = result.wordTokens.first
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }
}
