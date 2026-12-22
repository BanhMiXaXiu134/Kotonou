import SwiftUI
#if os(iOS)
import PhotosUI
import UIKit
#endif

/// Flagship Japanese Live Lens & Document Scanner (`#if os(iOS)`):
/// - Full-bleed live camera viewfinder with throttled (`~350ms`) off-`@MainActor` Vision `.fast` OCR.
/// - Liquid Glass shutter freezes the frame and runs `.accurate` Vision OCR (plus optional crop region).
/// - Tap any detected Japanese text block (live or frozen) to select/deselect directly into the editable
///   bottom tray with one-tap `Tra từ`, `Dịch câu`, and `Chép`.
public struct CameraOCRView: View {
    public let onSelectWord: (String) -> Void
    public var onTranslateText: ((String) -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(iOS)
    @State private var cameraController = CameraSessionController()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var frozenImage: UIImage?
    @State private var frozenCGImage: CGImage?
    @State private var activeImageSize: CGSize = .zero
    @State private var ocrResult: OCRResult?
    @State private var selectedObservationIDs: Set<Int> = []
    @State private var composerText: String = ""
    @State private var isLiveOCRInFlight = false
    @State private var isProcessingFrozen = false
    @State private var isCropping = false
    @State private var cropRectNormalized = CGRect(x: 0.08, y: 0.20, width: 0.84, height: 0.56)
    @State private var dragBaseCropRect: CGRect?
    @State private var focusPoint: CGPoint?
    @State private var focusFadeTask: Task<Void, Never>?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var accurateOCRTask: Task<Void, Never>?
    @State private var errorMessage: String?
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
        iosLensBody
        #else
        macFallbackBody
        #endif
    }

    // MARK: - iOS Live Lens & Document Scanner

    #if os(iOS)
    private var isFrozen: Bool {
        frozenImage != nil
    }

    private var activeText: String {
        composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var allObservationsSelected: Bool {
        guard let obs = ocrResult?.observations, !obs.isEmpty else { return false }
        return selectedObservationIDs.count == obs.count
    }

    private var iosLensBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                ZStack {
                    if let frozenImage {
                        Image(uiImage: frozenImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else if cameraController.authorizationState == .authorized {
                        CameraPreviewRepresentable(
                            session: cameraController.session,
                            onPinchZoom: { scale in cameraController.updateZoom(multiplier: scale) },
                            onPinchEnded: { cameraController.commitZoomGesture() },
                            onTapFocus: { devicePt, viewPt in
                                triggerTapToFocus(devicePoint: devicePt, viewPoint: viewPt)
                            }
                        )
                    } else {
                        cameraFallbackView
                    }

                    // Interactive highlight boxes (live or frozen)
                    if let observations = ocrResult?.observations, !observations.isEmpty, activeImageSize.width > 0 {
                        let mode: OCRPreviewContentMode = isFrozen ? .aspectFit : .aspectFill
                        ForEach(observations) { obs in
                            let rect = OCRService.mapVisionBoxToViewRect(
                                obs.boundingBox,
                                imageSize: activeImageSize,
                                containerSize: geo.size,
                                contentMode: mode
                            )
                            if rect.width > 4, rect.height > 4 {
                                let isSelected = selectedObservationIDs.contains(obs.id)
                                Button {
                                    toggleObservation(obs)
                                } label: {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? KotoTheme.aizomeIndigo.opacity(0.32)
                                                : Color.white.opacity(0.14)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(
                                                    isSelected ? KotoTheme.hanVietAccent : Color.white.opacity(0.75),
                                                    lineWidth: isSelected ? 2.0 : 1.0
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                                .frame(width: max(22, rect.width + 4), height: max(22, rect.height + 4))
                                .position(x: rect.midX, y: rect.midY)
                                .accessibilityLabel("Chọn đoạn: \(obs.text)")
                            }
                        }
                    }

                    // Optional focus crop rectangle in frozen mode
                    if isFrozen && isCropping {
                        let fitted = OCRService.mapVisionBoxToViewRect(
                            CGRect(x: 0, y: 0, width: 1, height: 1),
                            imageSize: activeImageSize,
                            containerSize: geo.size,
                            contentMode: .aspectFit
                        )
                        cropOverlay(in: fitted)
                    }

                    // Tap-to-focus indicator
                    if !isFrozen, let pt = focusPoint {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(KotoTheme.hanVietAccent, lineWidth: 1.8)
                            .frame(width: 68, height: 68)
                            .position(x: pt.x, y: pt.y)
                            .allowsHitTesting(false)
                    }
                }
            }
            .ignoresSafeArea()

            // Floating Calm Top Chrome + Bottom Shutter & Result Tray
            VStack(spacing: 12) {
                topFloatingBar

                Spacer(minLength: 12)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .liquidGlassCapsule(tint: KotoTheme.hanVietAccent.opacity(0.55), interactive: false)
                }

                if let toastMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(KotoTheme.jlptColor(for: 5))
                        Text(toastMessage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule(interactive: false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if isFrozen {
                    frozenControlsStrip
                } else if cameraController.authorizationState == .authorized {
                    liveShutterControl
                }

                bottomResultTray
            }
            .padding(.horizontal, 14)
            .padding(.top, 10 + DynamicIslandLayout.cameraTopBarExtraPadding(
                topSafeAreaInset: DynamicIslandLayout.currentWindowTopSafeAreaInset(),
                isLandscape: DynamicIslandLayout.currentIsLandscape(),
                isPad: DynamicIslandLayout.currentIsPad()
            ))
            .padding(.bottom, 14)
        }
        .animation(reduceMotion ? nil : Motion.safariSnappy, value: toastMessage)
        .animation(reduceMotion ? nil : Motion.nintendoSnap, value: isFrozen)
        .task {
            await cameraController.requestAndConfigure { cgImage, size in
                Task { @MainActor in
                    await handleLiveFrame(cgImage: cgImage, size: size)
                }
            }
        }
        .onDisappear {
            focusFadeTask?.cancel()
            toastTask?.cancel()
            accurateOCRTask?.cancel()
            accurateOCRTask = nil
            frozenImage = nil
            frozenCGImage = nil
            cameraController.stop()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPhotoPickerItem(newItem) }
        }
    }

    // MARK: - Top Floating Liquid Glass Chrome

    private var topFloatingBar: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    HapticService.selection()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Đóng")

                Spacer(minLength: 4)

                if let obs = ocrResult?.observations, !obs.isEmpty {
                    Button {
                        HapticService.selection()
                        if allObservationsSelected {
                            selectedObservationIDs = []
                        } else {
                            selectedObservationIDs = Set(obs.map(\.id))
                        }
                        syncComposerFromSelection()
                    } label: {
                        Text(allObservationsSelected ? "Bỏ chọn" : "Chọn tất cả")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .liquidGlassCapsule(
                                tint: allObservationsSelected ? KotoTheme.aizomeIndigo.opacity(0.6) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isFrozen ? KotoTheme.hanVietAccent : KotoTheme.jlptColor(for: 5))
                            .frame(width: 7, height: 7)
                        Text(isFrozen ? "Đã dừng khung hình" : "Quét chữ Nhật trực tiếp")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule(interactive: false)
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    if !isFrozen && cameraController.hasTorch {
                        Button {
                            HapticService.selection()
                            cameraController.toggleTorch()
                        } label: {
                            Image(systemName: cameraController.isTorchOn ? "bolt.fill" : "bolt.slash")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(cameraController.isTorchOn ? KotoTheme.hanVietAccent : .white)
                                .frame(width: 40, height: 40)
                                .liquidGlassCircle(
                                    tint: cameraController.isTorchOn ? KotoTheme.hanVietAccent.opacity(0.45) : nil,
                                    interactive: true
                                )
                        }
                        .buttonStyle(.tactile)
                        .accessibilityLabel(cameraController.isTorchOn ? "Tắt đèn flash" : "Bật đèn flash")
                    }

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("Chọn ảnh từ thư viện")
                }
            }
        }
    }

    // MARK: - Live Shutter / Frozen Controls

    private var liveShutterControl: some View {
        Button {
            HapticService.impact(.medium)
            freezeAndCapture()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.92), lineWidth: 3)
                    .frame(width: 72, height: 72)
                Circle()
                    .fill(Color.white)
                    .frame(width: 58, height: 58)
            }
            .liquidGlassCircle(interactive: true)
        }
        .buttonStyle(.tactile)
        .accessibilityLabel("Chụp và dừng khung hình")
    }

    private var frozenControlsStrip: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    HapticService.selection()
                    unfreezeToLiveCamera()
                } label: {
                    Label("Quét tiếp", systemImage: "camera.viewfinder")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.tactile)

                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                        isCropping.toggle()
                    }
                    if !isCropping, let cgImage = frozenCGImage {
                        runAccurateOCR(on: cgImage, regionOfInterest: nil)
                    }
                } label: {
                    Label(isCropping ? "Xong vùng cắt" : "Khung cắt", systemImage: "crop")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isCropping ? .white : .white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .liquidGlassCapsule(
                            tint: isCropping ? KotoTheme.aizomeIndigo.opacity(0.65) : nil,
                            interactive: true
                        )
                }
                .buttonStyle(.tactile)

                if isCropping {
                    Button {
                        HapticService.impact(.light)
                        if let cgImage = frozenCGImage {
                            let visionROI = CGRect(
                                x: cropRectNormalized.minX,
                                y: 1.0 - cropRectNormalized.maxY,
                                width: cropRectNormalized.width,
                                height: cropRectNormalized.height
                            )
                            runAccurateOCR(on: cgImage, regionOfInterest: visionROI)
                        }
                    } label: {
                        Label("Quét vùng này", systemImage: "text.viewfinder")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .liquidGlassCapsule(tint: KotoTheme.hanVietAccent.opacity(0.75), interactive: true)
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
    }

    // MARK: - Bottom Result Tray

    private var bottomResultTray: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isProcessingFrozen {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Đang nhận diện độ chính xác cao...")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(alignment: .top, spacing: 8) {
                TextField(
                    "Chạm khung chữ phía trên để chọn hoặc nhập tay...",
                    text: $composerText,
                    axis: .vertical
                )
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                if !composerText.isEmpty {
                    Button {
                        HapticService.selection()
                        selectedObservationIDs = []
                        composerText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xoá văn bản đã chọn")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        guard !activeText.isEmpty else { return }
                        HapticService.impact(.light)
                        onSelectWord(activeText)
                        dismiss()
                    } label: {
                        Label("Tra từ", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .liquidGlassPill(
                                tint: activeText.isEmpty ? nil : KotoTheme.aizomeIndigo.opacity(0.82),
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)
                    .disabled(activeText.isEmpty)

                    if let onTranslateText {
                        Button {
                            guard !activeText.isEmpty else { return }
                            HapticService.impact(.light)
                            onTranslateText(activeText)
                            dismiss()
                        } label: {
                            Label("Dịch câu", systemImage: "character.bubble.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .liquidGlassPill(
                                    tint: activeText.isEmpty ? nil : KotoTheme.hanVietAccent.opacity(0.80),
                                    interactive: true
                                )
                        }
                        .buttonStyle(.tactile)
                        .disabled(activeText.isEmpty)
                    }

                    Button {
                        guard !activeText.isEmpty else { return }
                        UIPasteboard.general.string = activeText
                        showToast("Đã sao chép")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 42)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .disabled(activeText.isEmpty)
                    .accessibilityLabel("Chép văn bản")
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 24, tint: Color.black.opacity(0.28), interactive: false)
    }

    // MARK: - Focus Crop Overlay

    private func cropOverlay(in fitted: CGRect) -> some View {
        let rect = CGRect(
            x: fitted.minX + cropRectNormalized.minX * fitted.width,
            y: fitted.minY + cropRectNormalized.minY * fitted.height,
            width: cropRectNormalized.width * fitted.width,
            height: cropRectNormalized.height * fitted.height
        )
        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(KotoTheme.hanVietAccent, lineWidth: 2.5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
                .frame(width: max(48, rect.width), height: max(48, rect.height))
                .position(x: rect.midX, y: rect.midY)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if dragBaseCropRect == nil { dragBaseCropRect = cropRectNormalized }
                            guard let base = dragBaseCropRect, fitted.width > 0, fitted.height > 0 else { return }
                            let dx = value.translation.width / fitted.width
                            let dy = value.translation.height / fitted.height
                            let nextX = max(0, min(1 - base.width, base.origin.x + dx))
                            let nextY = max(0, min(1 - base.height, base.origin.y + dy))
                            cropRectNormalized = CGRect(x: nextX, y: nextY, width: base.width, height: base.height)
                        }
                        .onEnded { _ in dragBaseCropRect = nil }
                )

            // Bottom-right resize handle
            Circle()
                .fill(KotoTheme.hanVietAccent)
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                .position(x: rect.maxX, y: rect.maxY)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if dragBaseCropRect == nil { dragBaseCropRect = cropRectNormalized }
                            guard let base = dragBaseCropRect, fitted.width > 0, fitted.height > 0 else { return }
                            let dw = value.translation.width / fitted.width
                            let dh = value.translation.height / fitted.height
                            let nextW = max(0.18, min(1 - base.minX, base.width + dw))
                            let nextH = max(0.14, min(1 - base.minY, base.height + dh))
                            cropRectNormalized = CGRect(x: base.minX, y: base.minY, width: nextW, height: nextH)
                        }
                        .onEnded { _ in dragBaseCropRect = nil }
                )
        }
    }

    // MARK: - Permission & Simulator Fallback

    private var cameraFallbackView: some View {
        VStack(spacing: 16) {
            Image(
                systemName: cameraController.authorizationState == .denied
                    ? "camera.fill.badge.ellipsis"
                    : "photo.on.rectangle.angled"
            )
            .font(.system(size: 42, weight: .semibold))
            .foregroundStyle(.white.opacity(0.82))

            Text(
                cameraController.authorizationState == .denied
                    ? "Chưa có quyền Camera"
                    : "Chọn ảnh để quét chữ Nhật"
            )
            .font(.title3.bold())
            .foregroundStyle(.white)

            Text(
                cameraController.authorizationState == .denied
                    ? "Hãy bật quyền truy cập Camera trong Cài đặt để quét trực tiếp, hoặc chọn ảnh từ thư viện."
                    : "Thiết bị này không có Camera khả dụng. Bạn có thể chọn ảnh chụp màn hình, trang sách hoặc manga để nhận diện ngay."
            )
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.78))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)

            HStack(spacing: 10) {
                if cameraController.authorizationState == .denied,
                   let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        openURL(settingsURL)
                    } label: {
                        Label("Mở Cài đặt", systemImage: "gearshape.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.85), interactive: true)
                    }
                    .buttonStyle(.tactile)
                }

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Chọn ảnh", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .liquidGlassPill(tint: KotoTheme.hanVietAccent.opacity(0.80), interactive: true)
                }
                .buttonStyle(.tactile)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Vision Pipeline

    private func handleLiveFrame(cgImage: CGImage, size: CGSize) async {
        guard !isFrozen, !isLiveOCRInFlight else { return }
        isLiveOCRInFlight = true
        defer { isLiveOCRInFlight = false }

        activeImageSize = size
        let service = dependencies.ocrService
        if let result = try? await service.recognizeJapaneseText(
            in: cgImage,
            orientation: .up,
            quality: .fast,
            requireJapanese: true
        ), !isFrozen {
            ocrResult = result
            selectedObservationIDs = selectedObservationIDs.filter { id in
                result.observations.contains(where: { $0.id == id })
            }
        }
    }

    private func freezeAndCapture() {
        errorMessage = nil
        cameraController.setLiveScanEnabled(false)
        cameraController.capturePhoto { result in
            Task { @MainActor in
                switch result {
                case .success(let image):
                    applyFrozenImage(image)
                case .failure(let error):
                    if let snapshot = cameraController.snapshotLatestFrame() {
                        applyFrozenImage(snapshot)
                    } else {
                        errorMessage = error.localizedDescription
                        cameraController.setLiveScanEnabled(true)
                    }
                }
            }
        }
    }

    private func applyFrozenImage(_ raw: UIImage) {
        let upright = raw.normalizedUpright(maxDimension: 2048)
        guard let cgImage = upright.cgImage else {
            errorMessage = "Không thể đọc dữ liệu ảnh."
            return
        }
        cameraController.pause()
        frozenImage = upright
        frozenCGImage = cgImage
        activeImageSize = CGSize(width: cgImage.width, height: cgImage.height)
        isCropping = false
        selectedObservationIDs = []
        composerText = ""
        runAccurateOCR(on: cgImage, regionOfInterest: nil)
    }

    private func runAccurateOCR(on cgImage: CGImage, regionOfInterest: CGRect?) {
        accurateOCRTask?.cancel()
        isProcessingFrozen = true
        errorMessage = nil
        let service = dependencies.ocrService
        accurateOCRTask = Task {
            do {
                let result = try await service.recognizeJapaneseText(
                    in: cgImage,
                    orientation: .up,
                    quality: .accurate,
                    regionOfInterest: regionOfInterest,
                    requireJapanese: false
                )
                guard !Task.isCancelled else { return }
                ocrResult = result
                selectedObservationIDs = Set(result.observations.map(\.id))
                syncComposerFromSelection()
                if result.observations.isEmpty {
                    errorMessage = "Không phát hiện chữ rõ ràng trong ảnh."
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            if !Task.isCancelled {
                isProcessingFrozen = false
            }
        }
    }

    private func unfreezeToLiveCamera() {
        accurateOCRTask?.cancel()
        accurateOCRTask = nil
        isProcessingFrozen = false
        frozenImage = nil
        frozenCGImage = nil
        isCropping = false
        ocrResult = nil
        selectedObservationIDs = []
        composerText = ""
        errorMessage = nil
        cameraController.resumeIfAuthorized()
    }

    private func loadPhotoPickerItem(_ item: PhotosPickerItem) async {
        errorMessage = nil
        guard let data = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage.downsampledUpright(from: data, maxPixelSize: 2048) else {
            errorMessage = "Không thể mở ảnh đã chọn."
            return
        }
        applyFrozenImage(uiImage)
    }

    private func toggleObservation(_ obs: OCRTextObservation) {
        HapticService.impact(.light)
        if selectedObservationIDs.contains(obs.id) {
            selectedObservationIDs.remove(obs.id)
        } else {
            selectedObservationIDs.insert(obs.id)
        }
        syncComposerFromSelection()
    }

    private func syncComposerFromSelection() {
        guard let result = ocrResult else {
            composerText = ""
            return
        }
        composerText = OCRService.assembleSelectedText(
            from: result.observations,
            selectedIDs: selectedObservationIDs
        )
    }

    private func triggerTapToFocus(devicePoint: CGPoint, viewPoint: CGPoint) {
        HapticService.selection()
        cameraController.focus(at: devicePoint)
        focusPoint = viewPoint
        focusFadeTask?.cancel()
        focusFadeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            focusPoint = nil
        }
    }

    private func showToast(_ message: String) {
        HapticService.notification(.success)
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
    #endif

    // MARK: - Minimal macOS Build Compatibility Stub (macOS frozen in v1.2)

    #if os(macOS)
    private var macFallbackBody: some View {
        ContentUnavailableView {
            Label("Quét ảnh OCR", systemImage: "text.viewfinder")
        } description: {
            Text("Tính năng Camera Live Lens chỉ khả dụng trên iOS.")
        } actions: {
            Button("Đóng") { dismiss() }
        }
        .frame(minWidth: 360, minHeight: 240)
    }
    #endif
}
