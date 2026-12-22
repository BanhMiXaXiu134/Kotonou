import SwiftUI
#if os(iOS)
@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import UIKit

public enum CameraAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

private final class CameraSessionBridge: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.personal.kotonou.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.personal.kotonou.camera.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext()

    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var liveScanEnabled = true
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var raw1xFactor: CGFloat = 1.0
    private var hasUltraWideLens = false
    private var baseZoomFactor: CGFloat = 1.0
    private var latestFrameCGImage: CGImage?

    var photoCompletion: ((Result<UIImage, Error>) -> Void)?
    var liveFrameHandler: (@Sendable (CGImage, CGSize) -> Void)?

    private static let liveFrameIntervalSeconds: CFTimeInterval = 0.35

    private func discoverBestBackCamera() -> (device: AVCaptureDevice, hasUltraWide: Bool, raw1x: CGFloat)? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        guard let device = discovery.devices.first else {
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back).map {
                ($0, false, 1.0)
            }
        }
        let hasUltraWide = device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera
        let raw1x: CGFloat = hasUltraWide
            ? CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 2.0)
            : 1.0
        return (device, hasUltraWide, max(1.0, raw1x))
    }

    func configureAndStart(completion: @escaping @Sendable (Bool, Bool, Bool, CGFloat) -> Void) {
        sessionQueue.async { [self] in
            if !isConfigured {
                session.beginConfiguration()
                session.sessionPreset = .photo

                guard let discovered = discoverBestBackCamera(),
                      let input = try? AVCaptureDeviceInput(device: discovered.device),
                      session.canAddInput(input),
                      session.canAddOutput(photoOutput) else {
                    session.commitConfiguration()
                    completion(false, false, false, 1.0)
                    return
                }

                session.addInput(input)
                session.addOutput(photoOutput)

                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(videoOutput) {
                    session.addOutput(videoOutput)
                    if let conn = videoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(90) {
                        conn.videoRotationAngle = 90
                    }
                }

                session.commitConfiguration()
                videoDevice = discovered.device
                hasUltraWideLens = discovered.hasUltraWide
                raw1xFactor = discovered.raw1x
                baseZoomFactor = discovered.raw1x
                isConfigured = true

                if discovered.raw1x > 1.0 {
                    try? discovered.device.lockForConfiguration()
                    discovered.device.videoZoomFactor = discovered.raw1x
                    discovered.device.unlockForConfiguration()
                }
            }

            if !session.isRunning {
                session.startRunning()
            }
            let hasTorch = videoDevice?.hasTorch ?? false
            let currentDisplay = (videoDevice?.videoZoomFactor ?? raw1xFactor) / max(1.0, raw1xFactor)
            completion(true, hasTorch, hasUltraWideLens, currentDisplay)
        }
    }

    func startRunning() {
        sessionQueue.async { [self] in
            if isConfigured && !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stopRunning(turnOffTorch: Bool = true, clearBuffers: Bool = false) {
        sessionQueue.async { [self] in
            if turnOffTorch, let device = videoDevice, device.hasTorch, device.torchMode != .off {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            if session.isRunning {
                session.stopRunning()
            }
            if clearBuffers {
                latestFrameCGImage = nil
                photoCompletion = nil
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

    func setDisplayZoom(_ displayFactor: CGFloat, completion: @escaping @Sendable (CGFloat) -> Void) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            let rawTarget = displayFactor * raw1xFactor
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, raw1xFactor * 4.0)
            let clamped = max(1.0, min(maxZoom, rawTarget))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                baseZoomFactor = clamped
                device.unlockForConfiguration()
                completion(clamped / max(1.0, raw1xFactor))
            } catch {
                completion(device.videoZoomFactor / max(1.0, raw1xFactor))
            }
        }
    }

    func updateZoom(multiplier: CGFloat, completion: @escaping @Sendable (CGFloat) -> Void) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, raw1xFactor * 4.0)
            let target = max(1.0, min(maxZoom, baseZoomFactor * multiplier))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
                completion(target / max(1.0, raw1xFactor))
            } catch {
                completion(device.videoZoomFactor / max(1.0, raw1xFactor))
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
                if let fallback = latestFrameCGImage {
                    completion(.success(UIImage(cgImage: fallback)))
                } else {
                    completion(.failure(NSError(
                        domain: "Kotonou.OCR",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Camera chưa sẵn sàng."]
                    )))
                }
                return
            }
            photoCompletion = completion
            photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func snapshotLatestFrame() -> UIImage? {
        latestFrameCGImage.map { UIImage(cgImage: $0) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let handler = photoCompletion
        photoCompletion = nil
        if let error {
            if let fallback = latestFrameCGImage {
                handler?(.success(UIImage(cgImage: fallback)))
            } else {
                handler?(.failure(error))
            }
            return
        }
        guard let data = photo.fileDataRepresentation(),
              let image = UIImage.downsampledUpright(from: data, maxPixelSize: 2048) else {
            if let fallback = latestFrameCGImage {
                handler?(.success(UIImage(cgImage: fallback)))
            } else {
                handler?(.failure(NSError(
                    domain: "Kotonou.OCR",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Không thể giải mã ảnh chụp."]
                )))
            }
            return
        }
        handler?(.success(image))
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard liveScanEnabled, let handler = liveFrameHandler else { return }
        let now = CACurrentMediaTime()
        guard now - lastFrameTimestamp >= Self.liveFrameIntervalSeconds else { return }
        lastFrameTimestamp = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        latestFrameCGImage = cgImage
        handler(cgImage, CGSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Manages `AVCaptureSession`, torch, zoom, focus, and throttled `~350ms` live video frames off `@MainActor`.
@MainActor
@Observable
public final class CameraSessionController {
    public var authorizationState: CameraAuthorizationState = .notDetermined
    public var hasTorch: Bool = false
    public var isTorchOn: Bool = false
    public var hasUltraWide: Bool = false
    public var displayZoomFactor: Double = 1.0

    public var availableZoomPresets: [Double] {
        hasUltraWide ? [0.5, 1.0, 2.0] : [1.0, 2.0]
    }

    private let bridge = CameraSessionBridge()
    public var session: AVCaptureSession { bridge.session }

    public init() {}

    public func requestAndConfigure(onLiveFrame: @escaping @Sendable (CGImage, CGSize) -> Void) async {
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

        bridge.configureAndStart { [weak self] ok, torchAvailable, ultraWide, initialZoom in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.authorizationState = ok ? .authorized : .unavailable
                self.hasTorch = torchAvailable
                self.hasUltraWide = ultraWide
                self.displayZoomFactor = Double(initialZoom)
            }
        }
    }

    public func resumeIfAuthorized() {
        guard authorizationState == .authorized else { return }
        bridge.setLiveScan(true)
        bridge.startRunning()
    }

    public func pause() {
        bridge.setLiveScan(false)
        bridge.stopRunning(turnOffTorch: true)
        isTorchOn = false
    }

    public func stop() {
        bridge.liveFrameHandler = nil
        bridge.setLiveScan(false)
        bridge.stopRunning(turnOffTorch: true, clearBuffers: true)
        isTorchOn = false
    }

    public func setLiveScanEnabled(_ enabled: Bool) {
        bridge.setLiveScan(enabled)
    }

    public func toggleTorch() {
        let next = !isTorchOn
        bridge.setTorch(next) { [weak self] actual in
            Task { @MainActor [weak self] in
                self?.isTorchOn = actual
            }
        }
    }

    public func setDisplayZoom(factor: Double) {
        bridge.setDisplayZoom(CGFloat(factor)) { [weak self] actual in
            Task { @MainActor [weak self] in
                self?.displayZoomFactor = Double(actual)
            }
        }
    }

    public func updateZoom(multiplier: CGFloat) {
        bridge.updateZoom(multiplier: multiplier) { [weak self] factor in
            Task { @MainActor [weak self] in
                self?.displayZoomFactor = Double(factor)
            }
        }
    }

    public func commitZoomGesture() {
        bridge.commitZoomGesture()
    }

    public func focus(at devicePoint: CGPoint) {
        bridge.focus(at: devicePoint)
    }

    public func snapshotLatestFrame() -> UIImage? {
        bridge.snapshotLatestFrame()
    }

    public func capturePhoto(completion: @escaping @Sendable (Result<UIImage, Error>) -> Void) {
        bridge.capturePhoto(completion: completion)
    }
}

public struct CameraPreviewRepresentable: UIViewRepresentable {
    public let session: AVCaptureSession
    public let onPinchZoom: (CGFloat) -> Void
    public let onPinchEnded: () -> Void
    public let onTapFocus: (CGPoint, CGPoint) -> Void

    public init(
        session: AVCaptureSession,
        onPinchZoom: @escaping (CGFloat) -> Void,
        onPinchEnded: @escaping () -> Void,
        onTapFocus: @escaping (CGPoint, CGPoint) -> Void
    ) {
        self.session = session
        self.onPinchZoom = onPinchZoom
        self.onPinchEnded = onPinchEnded
        self.onTapFocus = onTapFocus
    }

    public func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer?.session = session
        view.previewLayer?.videoGravity = .resizeAspectFill

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(tap)
        return view
    }

    public func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if let previewLayer = uiView.previewLayer, previewLayer.session !== session {
            previewLayer.session = session
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public final class PreviewUIView: UIView {
        public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }

    @MainActor
    public final class Coordinator: NSObject {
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
            guard let previewView = gesture.view as? PreviewUIView,
                  let previewLayer = previewView.previewLayer else { return }
            let viewPoint = gesture.location(in: previewView)
            let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
            parent.onTapFocus(devicePoint, viewPoint)
        }
    }
}

public extension UIImage {
    /// Decodes and downsamples image bytes directly via `ImageIO` with EXIF orientation applied,
    /// avoiding full-resolution RGBA allocations for 48MP captures before Vision OCR.
    static func downsampledUpright(from data: Data, maxPixelSize: CGFloat = 2048) -> UIImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) {
                let thumbnailOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
                    return UIImage(cgImage: cgImage)
                }
            }
            return UIImage(data: data)?.normalizedUpright(maxDimension: maxPixelSize)
        }
    }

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
#endif
