import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
@preconcurrency import AVFoundation
import CoreImage
import PhotosUI
import UIKit
#endif

/// Flagship cross-platform Japanese Camera & Photo OCR Scanner:
/// - iOS: Edge-to-edge live `AVCaptureSession` camera (pinch/quick `1×`/`2×` zoom, tap-to-focus reticle, torch,
///   Live Scan mode, shutter flash, `PhotosPicker`) + pixel-accurate interactive text boxes, instant word lookup
///   banner, and 1-tap handoff to `TranslateView`.
/// - macOS: Clipboard paste (`NSPasteboard`) or file picker (`NSOpenPanel`) with interactive text boxes and translate handoff.
public struct OCRScannerView: View {
    public let onSelectWord: (String) -> Void
    public var onTranslateText: ((String) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewImage: Image?
    @State private var previewPixelSize: CGSize = .zero
    @State private var ocrResult: OCRResult?
    @State private var selectedObservationID: Int?
    @State private var selectedToken: String?
    @State private var quickVocabPreview: VocabEntry?
    @State private var quickKanjiPreview: KanjiEntry?
    @State private var isLoadingQuickPreview = false
    @State private var isProcessing = false
    @State private var errorMessage: String?

    #if os(iOS)
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var cameraController = CameraScannerController()
    @State private var isLiveScanEnabled = false
    @State private var focusIndicatorPoint: CGPoint?
    @State private var showShutterFlash = false
    @Namespace private var ocrModeNamespace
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

    // MARK: - iOS Full-Bleed Live Camera + Captured Inspection

    #if os(iOS)
    private var iosScannerBody: some View {
        ZStack {
            Color(red: 0.055, green: 0.063, blue: 0.078).ignoresSafeArea()

            if let previewImage {
                capturedInspectionView(image: previewImage)
            } else {
                liveCameraView
            }

            if showShutterFlash {
                Color.white
                    .opacity(0.65)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .statusBarHidden(previewImage == nil)
        .task {
            await cameraController.requestAndConfigure { cgImage in
                Task { @MainActor in
                    guard previewImage == nil, isLiveScanEnabled, !isProcessing else { return }
                    await runLiveScanOCR(on: cgImage)
                }
            }
        }
        .onDisappear {
            cameraController.stop()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPhotoPickerItem(newItem) }
        }
        .onChange(of: isLiveScanEnabled) { _, enabled in
            cameraController.setLiveScanEnabled(enabled)
            if !enabled && previewImage == nil {
                ocrResult = nil
                selectedObservationID = nil
            }
        }
        .task(id: selectedToken) {
            await loadQuickTokenPreview()
        }
    }

    @MainActor @ViewBuilder
    private var liveCameraView: some View {
        ZStack {
            switch cameraController.authorizationState {
            case .authorized:
                CameraPreviewRepresentable(
                    session: cameraController.session,
                    onPinchZoom: { scaleDelta in
                        cameraController.updateZoom(multiplier: scaleDelta)
                    },
                    onPinchEnded: {
                        cameraController.commitZoomGesture()
                    },
                    onTapFocus: { devicePoint, viewPoint in
                        HapticService.selection()
                        cameraController.focus(at: devicePoint)
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            focusIndicatorPoint = viewPoint
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(0.95))
                            if focusIndicatorPoint == viewPoint {
                                withAnimation(reduceMotion ? nil : Motion.snappy) {
                                    focusIndicatorPoint = nil
                                }
                            }
                        }
                    }
                )
                .ignoresSafeArea()

                if let liveBoxes = ocrResult?.observations, !liveBoxes.isEmpty, isLiveScanEnabled {
                    GeometryReader { geo in
                        ForEach(liveBoxes) { obs in
                            let rect = visionRectToNormalizedFillRect(obs.boundingBox, containerSize: geo.size)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color(red: 0.478, green: 0.608, blue: 1.0), lineWidth: 1.6)
                                .background(
                                    Color(red: 0.478, green: 0.608, blue: 1.0)
                                        .opacity(0.16)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                )
                                .frame(width: max(12, rect.width), height: max(12, rect.height))
                                .position(x: rect.midX, y: rect.midY)
                        }
                    }
                    .allowsHitTesting(false)
                }

                if let pt = focusIndicatorPoint {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(red: 0.98, green: 0.84, blue: 0.35), lineWidth: 1.8)
                            .frame(width: 68, height: 68)
                        Circle()
                            .fill(Color(red: 0.98, green: 0.84, blue: 0.35))
                            .frame(width: 5, height: 5)
                    }
                    .position(pt)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 1.18).combined(with: .opacity))
                }

            case .notDetermined:
                ProgressView("Đang khởi tạo camera...")
                    .tint(.white)
                    .foregroundStyle(.white)

            case .denied, .unavailable:
                cameraPermissionFallback
            }

            // Floating Apple Camera Liquid Glass HUD
            VStack(spacing: 12) {
                iosTopFloatingHUD

                iosLiveStatusBanner

                Spacer()

                if isLiveScanEnabled, let ocrResult, !ocrResult.wordTokens.isEmpty {
                    liveScanTokenDrawer(ocrResult)
                        .padding(.bottom, 4)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(KotoTheme.hanVietAccent.opacity(0.88), in: Capsule())
                }

                if cameraController.authorizationState == .authorized {
                    iosQuickZoomPill
                }

                iosBottomShutterDock
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 22)
        }
    }

    @MainActor @ViewBuilder
    private var iosTopFloatingHUD: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    cameraController.stop()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Đóng máy quét OCR")

                Spacer(minLength: 4)

                // Morphing Camera Mode Capsule
                HStack(spacing: 2) {
                    modeSegmentButton(title: "Chụp ảnh", active: !isLiveScanEnabled) {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            isLiveScanEnabled = false
                        }
                    }

                    modeSegmentButton(title: "Quét trực tiếp", active: isLiveScanEnabled) {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.snappy) {
                            isLiveScanEnabled = true
                        }
                    }
                }
                .padding(3)
                .liquidGlassPill()

                Spacer(minLength: 4)

                Button {
                    HapticService.selection()
                    cameraController.toggleTorch()
                } label: {
                    Image(systemName: cameraController.isTorchOn ? "bolt.fill" : "bolt.slash.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(cameraController.isTorchOn ? Color.yellow : .white.opacity(cameraController.hasTorch ? 1.0 : 0.4))
                        .frame(width: 42, height: 42)
                        .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.tactile)
                .disabled(!cameraController.hasTorch)
                .accessibilityLabel("Đèn flash")
            }
        }
    }

    @MainActor @ViewBuilder
    private func modeSegmentButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.78))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    if active {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                            .adaptiveGlassEffectID("ocrActiveMode", in: ocrModeNamespace)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var iosLiveStatusBanner: some View {
        let count = ocrResult?.lines.count ?? 0
        let message = (isLiveScanEnabled && count > 0)
            ? "Đã nhận diện \(count) dòng"
            : "Hướng camera vào văn bản tiếng Nhật"

        return HStack(spacing: 6) {
            Circle()
                .fill((isLiveScanEnabled && count > 0) ? KotoTheme.jlptColor(for: 5) : Color.white.opacity(0.6))
                .frame(width: 7, height: 7)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .liquidGlassPill()
        .animation(reduceMotion ? nil : Motion.snappy, value: count)
    }

    @MainActor @ViewBuilder
    private var iosQuickZoomPill: some View {
        let isTwoX = cameraController.zoomFactor >= 1.75
        AdaptiveGlassContainer(spacing: 6) {
            HStack(spacing: 4) {
                Button {
                    HapticService.selection()
                    cameraController.setZoom(factor: 1.0)
                } label: {
                    Text("1×")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(!isTwoX ? Color.yellow : .white.opacity(0.82))
                        .frame(width: 34, height: 28)
                        .background(!isTwoX ? Color.white.opacity(0.20) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    HapticService.selection()
                    cameraController.setZoom(factor: 2.0)
                } label: {
                    Text("2×")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(isTwoX ? Color.yellow : .white.opacity(0.82))
                        .frame(width: 34, height: 28)
                        .background(isTwoX ? Color.white.opacity(0.20) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(3)
            .liquidGlassPill(interactive: true)
        }
    }

    @MainActor @ViewBuilder
    private var iosBottomShutterDock: some View {
        AdaptiveGlassContainer(spacing: 24) {
            HStack(alignment: .center, spacing: 28) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.title3)
                        Text("Thư viện")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 56)
                    .liquidGlassPill(interactive: true)
                }

                Button {
                    HapticService.impact(.medium)
                    triggerShutterFlash()
                    capturePhotoAndScan()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(.white, lineWidth: 3.5)
                            .frame(width: 74, height: 74)
                        Circle()
                            .fill(.white)
                            .frame(width: 60, height: 60)
                        if isProcessing && !isLiveScanEnabled {
                            ProgressView()
                                .tint(Color(red: 0.118, green: 0.227, blue: 0.541))
                        }
                    }
                }
                .buttonStyle(.tactile)
                .disabled(cameraController.authorizationState != .authorized || (isProcessing && !isLiveScanEnabled))
                .accessibilityLabel("Chụp và nhận diện chữ")

                Button {
                    HapticService.selection()
                    ocrResult = nil
                    selectedObservationID = nil
                    cameraController.setZoom(factor: 1.0)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.title3)
                        Text("Đặt lại")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 56)
                    .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.tactile)
            }
        }
    }

    private func triggerShutterFlash() {
        guard !reduceMotion else { return }
        withAnimation(.easeIn(duration: 0.06)) {
            showShutterFlash = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.easeOut(duration: 0.16)) {
                showShutterFlash = false
            }
        }
    }

    private func liveScanTokenDrawer(_ result: OCRResult) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(result.wordTokens.prefix(16), id: \.self) { token in
                        Button {
                            HapticService.selection()
                            cameraController.stop()
                            onSelectWord(token)
                            dismiss()
                        } label: {
                            Text(token)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .liquidGlassPill(interactive: true)
                        }
                        .buttonStyle(.tactile)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.vertical, 4)
    }

    private var cameraPermissionFallback: some View {
        VStack(spacing: 16) {
            Image(systemName: cameraController.authorizationState == .unavailable ? "camera.badge.ellipsis" : "camera.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.88))

            Text(
                cameraController.authorizationState == .unavailable
                    ? "Camera không khả dụng"
                    : "Chưa cấp quyền Camera"
            )
            .font(.headline)
            .foregroundStyle(.white)

            Text(
                cameraController.authorizationState == .unavailable
                    ? "Thiết bị này không hỗ trợ camera trực tiếp. Bạn vẫn có thể chọn ảnh sách/truyện từ Thư viện."
                    : "Hãy cho phép KotoVN truy cập Camera trong Cài đặt để quét chữ tiếng Nhật."
            )
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.75))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)

            AdaptiveGlassContainer(spacing: 12) {
                HStack(spacing: 12) {
                    if cameraController.authorizationState == .denied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        } label: {
                            Label("Mở Cài đặt", systemImage: "gear")
                                .font(.subheadline.weight(.semibold))
                        }
                        .adaptiveGlassButtonStyle(prominent: true)
                    }

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Chọn từ Thư viện", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .liquidGlassPill(interactive: true)
                    }
                }
            }
        }
    }

    @MainActor @ViewBuilder
    private func capturedInspectionView(image: Image) -> some View {
        VStack(spacing: 0) {
            AdaptiveGlassContainer(spacing: 10) {
                HStack {
                    Button {
                        HapticService.selection()
                        resetToLiveCamera()
                    } label: {
                        Label("Chụp lại", systemImage: "camera")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .liquidGlassPill(interactive: true)
                    }
                    .buttonStyle(.tactile)

                    Spacer()

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Thư viện", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .liquidGlassPill(interactive: true)
                    }

                    Button {
                        cameraController.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .liquidGlassPill(interactive: true)
                    }
                    .buttonStyle(.tactile)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Pixel-accurate aspectFit image canvas + selectable Vision bounding boxes
            imageWithOverlayBoxes(image: image)
                .frame(maxWidth: .infinity, maxHeight: 330)
                .padding(.horizontal, 12)

            // Bottom Liquid Glass / Editorial Result Panel
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Đang nhận diện văn bản tiếng Nhật...")
                                .font(.subheadline)
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.hanVietAccent)
                    }

                    if let ocrResult {
                        resultSection(ocrResult)
                    }
                }
                .padding(18)
            }
            .background(KotoTheme.editorialCanvas)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.6)
            )
            .ignoresSafeArea(edges: .bottom)
            .padding(.top, 8)
        }
    }

    private func resetToLiveCamera() {
        previewImage = nil
        previewPixelSize = .zero
        ocrResult = nil
        selectedObservationID = nil
        selectedToken = nil
        quickVocabPreview = nil
        quickKanjiPreview = nil
        errorMessage = nil
        cameraController.resumeIfAuthorized()
    }
    #endif

    // MARK: - macOS Scanner Body

    #if os(macOS)
    private var macScannerBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    macSourceActions

                    if let previewImage {
                        imageWithOverlayBoxes(image: previewImage)
                            .frame(maxHeight: 280)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .liquidGlassCard(cornerRadius: 16)
                    }

                    if isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Đang nhận diện văn bản tiếng Nhật...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 14)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .padding(12)
                            .liquidGlassCard(cornerRadius: 12, tint: .red)
                    }

                    if let ocrResult {
                        resultSection(ocrResult)
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
            .background(LiquidGlassBackdrop())
            .navigationTitle("Quét chữ tiếng Nhật (OCR)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .frame(minWidth: 500, minHeight: 520)
        .task(id: selectedToken) {
            await loadQuickTokenPreview()
        }
    }

    @MainActor @ViewBuilder
    private var macSourceActions: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    pasteFromClipboard()
                } label: {
                    Label("Dán từ Clipboard", systemImage: "doc.on.clipboard")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .liquidGlassPill(tint: .accentColor, interactive: true)
                }
                .buttonStyle(.plain)

                Button {
                    openImageFilePanel()
                } label: {
                    Label("Chọn ảnh...", systemImage: "photo.on.rectangle")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
    #endif

    // MARK: - Pixel-Accurate Overlay & Interactive Word Lookup Panel

    @ViewBuilder
    private func imageWithOverlayBoxes(image: Image) -> some View {
        GeometryReader { geo in
            let fitted = aspectFitRect(imageSize: previewPixelSize, inside: geo.size)
            ZStack(alignment: .topLeading) {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                if let observations = ocrResult?.observations, fitted.width > 0, fitted.height > 0 {
                    ForEach(observations) { obs in
                        let rect = visionRect(obs.boundingBox, inFittedImageRect: fitted)
                        let isSelected = selectedObservationID == obs.id
                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? nil : Motion.snappy) {
                                selectedObservationID = isSelected ? nil : obs.id
                                selectedToken = obs.tokens.first
                            }
                        } label: {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(
                                    isSelected ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo,
                                    lineWidth: isSelected ? 2.2 : 1.5
                                )
                                .background(
                                    (isSelected ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                                        .opacity(isSelected ? 0.24 : 0.12)
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                )
                        }
                        .buttonStyle(.plain)
                        .frame(width: max(12, rect.width), height: max(12, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func resultSection(_ result: OCRResult) -> some View {
        let activeObs = selectedObservationID.flatMap { id in
            result.observations.first(where: { $0.id == id })
        }
        let tokensToShow = activeObs?.tokens ?? result.wordTokens

        VStack(alignment: .leading, spacing: 14) {
            if result.fullText.isEmpty {
                Text("Không tìm thấy văn bản tiếng Nhật trong ảnh.")
                    .font(.subheadline)
                    .foregroundStyle(KotoTheme.inkSecondary)
            } else {
                if let token = selectedToken {
                    quickPreviewCard(for: token)
                }

                HStack {
                    Text(activeObs != nil ? "Từ trong vùng đã chọn" : "Chạm từ để xem nhanh")
                        .font(.headline)
                        .foregroundStyle(KotoTheme.inkPrimary)

                    Spacer()

                    if activeObs != nil {
                        Button("Hiện tất cả") {
                            selectedObservationID = nil
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                }

                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(tokensToShow, id: \.self) { token in
                        let isSelected = selectedToken == token
                        Button {
                            HapticService.selection()
                            withAnimation(reduceMotion ? nil : Motion.snappy) {
                                selectedToken = token
                            }
                        } label: {
                            Text(token)
                                .font(.body.weight(.medium))
                                .foregroundStyle(isSelected ? Color.white : KotoTheme.aizomeIndigo)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? KotoTheme.aizomeIndigo : KotoTheme.aizomeSoftSurface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(KotoTheme.aizomeIndigo.opacity(0.28), lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.tactile)
                    }
                }

                if let onTranslateText {
                    Button {
                        HapticService.selection()
                        #if os(iOS)
                        cameraController.stop()
                        #endif
                        onTranslateText(activeObs?.text ?? result.fullText)
                        dismiss()
                    } label: {
                        Label("Dịch đoạn văn này", systemImage: "character.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .adaptiveGlassButtonStyle(prominent: true)
                }

                Divider().overlay(KotoTheme.editorialSeparator)

                Text("Văn bản gốc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KotoTheme.inkSecondary)

                Text(activeObs?.text ?? result.fullText)
                    .font(.body)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.6)
                    )
            }
        }
    }

    @ViewBuilder
    private func quickPreviewCard(for token: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if let vocab = quickVocabPreview {
                    Text(vocab.headword)
                        .font(.title3.bold())
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    if vocab.headword != vocab.reading && !vocab.reading.isEmpty {
                        Text(vocab.reading)
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    if !vocab.hanViet.isEmpty {
                        HanVietBadge(vocab.hanViet)
                    }
                    if let jlpt = vocab.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                } else if let kanji = quickKanjiPreview {
                    Text(kanji.literal)
                        .font(.title3.bold())
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                    if !kanji.hanViet.isEmpty {
                        HanVietBadge(kanji.hanViet)
                    }
                    if let jlpt = kanji.jlptLabel {
                        JLPTBadge(label: jlpt)
                    }
                } else {
                    Text(token)
                        .font(.title3.bold())
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                }

                Spacer()

                Button {
                    HapticService.selection()
                    speechService.speak(quickVocabPreview?.reading ?? token)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)
                        .frame(width: 30, height: 30)
                        .background(KotoTheme.aizomeSoftSurface, in: Circle())
                }
                .buttonStyle(.tactile)

                Button {
                    HapticService.selection()
                    #if os(iOS)
                    cameraController.stop()
                    #endif
                    onSelectWord(token)
                    dismiss()
                } label: {
                    Text("Mở chi tiết")
                        .font(.caption.weight(.semibold))
                }
                .adaptiveGlassButtonStyle(prominent: true)
            }

            if isLoadingQuickPreview {
                ProgressView()
                    .controlSize(.small)
            } else if let vocab = quickVocabPreview {
                Text(vocab.cleanMeaningsVi)
                    .font(.subheadline)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(2)
            } else if let kanji = quickKanjiPreview {
                Text(VocabEntry.stripEnglishMarker(kanji.meaningVi))
                    .font(.subheadline)
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .lineLimit(2)
            } else {
                Text("Chạm 'Mở chi tiết' để tìm \"\(token)\" trong toàn bộ từ điển.")
                    .font(.caption)
                    .foregroundStyle(KotoTheme.inkSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(KotoTheme.aizomeIndigo.opacity(0.28), lineWidth: 1)
        )
    }

    private func loadQuickTokenPreview() async {
        quickVocabPreview = nil
        quickKanjiPreview = nil
        guard let token = selectedToken, !token.isEmpty, let db = dependencies.database else {
            return
        }
        isLoadingQuickPreview = true
        let vocab = try? await db.searchVocab(query: token, limit: 1).first
        let kanji = (vocab == nil) ? (try? await db.searchKanji(query: token, limit: 1).first) : nil
        if selectedToken == token {
            quickVocabPreview = vocab
            quickKanjiPreview = kanji
            isLoadingQuickPreview = false
        }
    }

    // MARK: - Coordinate Mapping

    private func aspectFitRect(imageSize: CGSize, inside containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func visionRect(_ box: CGRect, inFittedImageRect fitted: CGRect) -> CGRect {
        CGRect(
            x: fitted.minX + box.minX * fitted.width,
            y: fitted.minY + (1.0 - box.maxY) * fitted.height,
            width: box.width * fitted.width,
            height: box.height * fitted.height
        )
    }

    private func visionRectToNormalizedFillRect(_ box: CGRect, containerSize: CGSize) -> CGRect {
        CGRect(
            x: box.minX * containerSize.width,
            y: (1.0 - box.maxY) * containerSize.height,
            width: box.width * containerSize.width,
            height: box.height * containerSize.height
        )
    }

    // MARK: - Image Loading & OCR Execution

    #if os(macOS)
    private func pasteFromClipboard() {
        errorMessage = nil
        selectedObservationID = nil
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
            selectedObservationID = nil
            selectedToken = nil
            previewImage = Image(nsImage: nsImage)
            previewPixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            runOCR(on: cgImage)
        }
    }
    #else
    private func loadPhotoPickerItem(_ item: PhotosPickerItem) async {
        errorMessage = nil
        do {
            if let data = try await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data) {
                processUIImage(uiImage)
            }
        } catch {
            errorMessage = error.localizedDescription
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
        selectedObservationID = nil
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
        do {
            let result = try await service.recognizeJapaneseText(in: cgImage, orientation: .right)
            if previewImage == nil && isLiveScanEnabled {
                ocrResult = result
            }
        } catch {
            // Keep live scanner silent on transient frame errors
        }
        isProcessing = false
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
                selectedToken = result.wordTokens.first
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }
}

#if os(iOS)
private extension UIImage {
    func normalizedUpright(maxDimension: CGFloat) -> UIImage {
        let currentSize = size
        guard currentSize.width > 0, currentSize.height > 0 else { return self }
        let longest = max(currentSize.width, currentSize.height)
        let ratio = longest > maxDimension ? (maxDimension / longest) : 1.0
        if imageOrientation == .up && ratio == 1.0 {
            return self
        }
        let targetSize = CGSize(
            width: floor(currentSize.width * ratio),
            height: floor(currentSize.height * ratio)
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

private enum CameraAuthorizationState: Equatable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

private final class CameraSessionBridge: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.personal.kotovn.camera.session")
    private let videoQueue = DispatchQueue(label: "com.personal.kotovn.camera.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext()

    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var liveScanEnabled = false
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var baseZoomFactor: CGFloat = 1.0

    var photoCompletion: ((Result<UIImage, Error>) -> Void)?
    var liveFrameHandler: (@Sendable (CGImage) -> Void)?

    func configureAndStart(completion: @escaping @Sendable (Bool, Bool) -> Void) {
        sessionQueue.async { [self] in
            if !isConfigured {
                session.beginConfiguration()
                session.sessionPreset = .photo

                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input),
                      session.canAddOutput(photoOutput) else {
                    session.commitConfiguration()
                    completion(false, false)
                    return
                }

                session.addInput(input)
                session.addOutput(photoOutput)

                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(videoOutput) {
                    session.addOutput(videoOutput)
                }

                session.commitConfiguration()
                videoDevice = device
                isConfigured = true
            }

            if !session.isRunning {
                session.startRunning()
            }
            let hasTorch = videoDevice?.hasTorch ?? false
            completion(true, hasTorch)
        }
    }

    func startRunning() {
        sessionQueue.async { [self] in
            if isConfigured && !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stopRunning(turnOffTorch: Bool = true) {
        sessionQueue.async { [self] in
            if turnOffTorch, let device = videoDevice, device.hasTorch, device.torchMode != .off {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func setLiveScan(_ enabled: Bool) {
        sessionQueue.async { [self] in
            liveScanEnabled = enabled
        }
    }

    func setTorch(_ on: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        sessionQueue.async { [self] in
            guard let device = videoDevice, device.hasTorch else {
                completion(false)
                return
            }
            do {
                try device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
                completion(device.torchMode == .on)
            } catch {
                completion(false)
            }
        }
    }

    func setAbsoluteZoom(_ factor: CGFloat, completion: @escaping @Sendable (CGFloat) -> Void) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 6.0)
            let clamped = max(1.0, min(maxZoom, factor))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                baseZoomFactor = clamped
                device.unlockForConfiguration()
                completion(clamped)
            } catch {
                completion(device.videoZoomFactor)
            }
        }
    }

    func updateZoom(multiplier: CGFloat, completion: @escaping @Sendable (CGFloat) -> Void) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 6.0)
            let target = max(1.0, min(maxZoom, baseZoomFactor * multiplier))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
                completion(target)
            } catch {
                completion(device.videoZoomFactor)
            }
        }
    }

    func commitZoomGesture() {
        sessionQueue.async { [self] in
            if let device = videoDevice {
                baseZoomFactor = device.videoZoomFactor
            }
        }
    }

    func focus(at devicePoint: CGPoint) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore transient focus lock errors
            }
        }
    }

    func capturePhoto(completion: @escaping @Sendable (Result<UIImage, Error>) -> Void) {
        sessionQueue.async { [self] in
            guard isConfigured, session.isRunning else {
                completion(.failure(NSError(domain: "KotoVN.OCR", code: -1, userInfo: [NSLocalizedDescriptionKey: "Camera chưa sẵn sàng."])))
                return
            }
            photoCompletion = completion
            let settings = AVCapturePhotoSettings()
            photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let handler = photoCompletion
        photoCompletion = nil

        if let error {
            handler?(.failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else {
            handler?(.failure(NSError(domain: "KotoVN.OCR", code: -2, userInfo: [NSLocalizedDescriptionKey: "Không thể giải mã ảnh chụp."])))
            return
        }
        handler?(.success(image))
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard liveScanEnabled, let handler = liveFrameHandler else { return }
        let now = CACurrentMediaTime()
        guard now - lastFrameTimestamp >= 1.35 else { return }
        lastFrameTimestamp = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        handler(cgImage)
    }
}

@MainActor
@Observable
private final class CameraScannerController {
    var authorizationState: CameraAuthorizationState = .notDetermined
    var hasTorch: Bool = false
    var isTorchOn: Bool = false
    var zoomFactor: CGFloat = 1.0

    private let bridge = CameraSessionBridge()
    var session: AVCaptureSession { bridge.session }

    func requestAndConfigure(onLiveFrame: @escaping @Sendable (CGImage) -> Void) async {
        bridge.liveFrameHandler = onLiveFrame

        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            authorizationState = .unavailable
            return
        }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let granted: Bool
        switch status {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .video)
        default:
            granted = false
        }

        guard granted else {
            authorizationState = .denied
            return
        }

        bridge.configureAndStart { [weak self] ok, torchAvailable in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.authorizationState = ok ? .authorized : .unavailable
                self.hasTorch = torchAvailable
            }
        }
    }

    func resumeIfAuthorized() {
        guard authorizationState == .authorized else { return }
        bridge.startRunning()
    }

    func pause() {
        bridge.stopRunning(turnOffTorch: true)
        isTorchOn = false
    }

    func stop() {
        bridge.stopRunning(turnOffTorch: true)
        isTorchOn = false
    }

    func setLiveScanEnabled(_ enabled: Bool) {
        bridge.setLiveScan(enabled)
    }

    func toggleTorch() {
        let next = !isTorchOn
        bridge.setTorch(next) { [weak self] actual in
            Task { @MainActor [weak self] in
                self?.isTorchOn = actual
            }
        }
    }

    func setZoom(factor: CGFloat) {
        bridge.setAbsoluteZoom(factor) { [weak self] actual in
            Task { @MainActor [weak self] in
                self?.zoomFactor = actual
            }
        }
    }

    func updateZoom(multiplier: CGFloat) {
        bridge.updateZoom(multiplier: multiplier) { [weak self] factor in
            Task { @MainActor [weak self] in
                self?.zoomFactor = factor
            }
        }
    }

    func commitZoomGesture() {
        bridge.commitZoomGesture()
    }

    func focus(at devicePoint: CGPoint) {
        bridge.focus(at: devicePoint)
    }

    func capturePhoto(completion: @escaping @Sendable (Result<UIImage, Error>) -> Void) {
        bridge.capturePhoto(completion: completion)
    }
}

private struct CameraPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    let onPinchZoom: (CGFloat) -> Void
    let onPinchEnded: () -> Void
    let onTapFocus: (CGPoint, CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject {
        let parent: CameraPreviewRepresentable
        init(_ parent: CameraPreviewRepresentable) { self.parent = parent }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .changed:
                parent.onPinchZoom(gesture.scale)
            case .ended, .cancelled:
                parent.onPinchEnded()
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let previewView = gesture.view as? PreviewUIView else { return }
            let viewPoint = gesture.location(in: previewView)
            let devicePoint = previewView.previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
            parent.onTapFocus(devicePoint, viewPoint)
        }
    }
}
#endif
