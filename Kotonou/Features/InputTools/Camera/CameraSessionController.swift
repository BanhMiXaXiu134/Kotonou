import SwiftUI
#if os(iOS)
@preconcurrency import AVFoundation
import CoreImage
import UIKit

public enum CameraAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

private final class CameraSessionBridge: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.personal.kotonou.camera.session")
    private let videoQueue = DispatchQueue(label: "com.personal.kotonou.camera.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext()

    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var liveScanEnabled = false
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var raw1xFactor: CGFloat = 1.0
    private var hasUltraWideLens = false
    private var baseZoomFactor: CGFloat = 1.0

    var photoCompletion: ((Result<UIImage, Error>) -> Void)?
    var liveFrameHandler: (@Sendable (CGImage) -> Void)?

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

    func configureAndStart(completion: @escaping @Sendable (Bool, Bool, Bool, CGFloat, Float, Float) -> Void) {
        sessionQueue.async { [self] in
            if !isConfigured {
                session.beginConfiguration()
                session.sessionPreset = .photo

                guard let discovered = discoverBestBackCamera(),
                      let input = try? AVCaptureDeviceInput(device: discovered.device),
                      session.canAddInput(input),
                      session.canAddOutput(photoOutput) else {
                    session.commitConfiguration()
                    completion(false, false, false, 1.0, -2.0, 2.0)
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
            let minBias = videoDevice?.minExposureTargetBias ?? -2.0
            let maxBias = videoDevice?.maxExposureTargetBias ?? 2.0
            completion(true, hasTorch, hasUltraWideLens, currentDisplay, minBias, maxBias)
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

    func focus(at devicePoint: CGPoint, resetExposure: Bool = true) {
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
                if resetExposure {
                    device.setExposureTargetBias(0.0, completionHandler: nil)
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore transient lock errors
            }
        }
    }

    func setExposureBias(_ bias: Float) {
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return }
            let clamped = max(device.minExposureTargetBias, min(device.maxExposureTargetBias, bias))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                // Ignore transient exposure errors
            }
        }
    }

    func capturePhoto(completion: @escaping @Sendable (Result<UIImage, Error>) -> Void) {
        sessionQueue.async { [self] in
            guard isConfigured, session.isRunning else {
                completion(.failure(NSError(domain: "Kotonou.OCR", code: -1, userInfo: [NSLocalizedDescriptionKey: "Camera chưa sẵn sàng."])))
                return
            }
            photoCompletion = completion
            photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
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
            handler?(.failure(NSError(domain: "Kotonou.OCR", code: -2, userInfo: [NSLocalizedDescriptionKey: "Không thể giải mã ảnh chụp."])))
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
public final class CameraSessionController {
    public var authorizationState: CameraAuthorizationState = .notDetermined
    public var hasTorch: Bool = false
    public var isTorchOn: Bool = false
    public var hasUltraWide: Bool = false
    public var displayZoomFactor: Double = 1.0
    public var exposureBias: Float = 0.0
    public var minExposureBias: Float = -2.0
    public var maxExposureBias: Float = 2.0

    public var availableZoomPresets: [Double] {
        hasUltraWide ? [0.5, 1.0, 2.0] : [1.0, 2.0]
    }

    private let bridge = CameraSessionBridge()
    public var session: AVCaptureSession { bridge.session }

    public init() {}

    public func requestAndConfigure(onLiveFrame: @escaping @Sendable (CGImage) -> Void) async {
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

        bridge.configureAndStart { [weak self] ok, torchAvailable, ultraWide, initialZoom, minExp, maxExp in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.authorizationState = ok ? .authorized : .unavailable
                self.hasTorch = torchAvailable
                self.hasUltraWide = ultraWide
                self.displayZoomFactor = Double(initialZoom)
                self.minExposureBias = minExp
                self.maxExposureBias = maxExp
            }
        }
    }

    public func resumeIfAuthorized() {
        guard authorizationState == .authorized else { return }
        bridge.startRunning()
    }

    public func pause() {
        bridge.stopRunning(turnOffTorch: true)
        isTorchOn = false
    }

    public func stop() {
        bridge.stopRunning(turnOffTorch: true)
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
        exposureBias = 0.0
        bridge.focus(at: devicePoint, resetExposure: true)
    }

    public func setExposureBias(_ bias: Float) {
        exposureBias = max(-2.0, min(2.0, bias))
        bridge.setExposureBias(exposureBias)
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

    public func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(tap)
        return view
    }

    public func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public final class PreviewUIView: UIView {
        public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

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
            guard let previewView = gesture.view as? PreviewUIView else { return }
            let viewPoint = gesture.location(in: previewView)
            let devicePoint = previewView.previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
            parent.onTapFocus(devicePoint, viewPoint)
        }
    }
}

public extension UIImage {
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
