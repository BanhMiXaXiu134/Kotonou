import AVFoundation
import Foundation
import Observation
import Speech

public enum VoiceLocale: String, CaseIterable, Identifiable, Sendable {
    case japanese = "ja-JP"
    case vietnamese = "vi-VN"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .japanese: return "日本語"
        case .vietnamese: return "Tiếng Việt"
        }
    }

    public var hintText: String {
        switch self {
        case .japanese: return "Hãy nói từ vựng hoặc câu tiếng Nhật..."
        case .vietnamese: return "Hãy nói nghĩa tiếng Việt hoặc âm Hán-Việt..."
        }
    }
}

public enum VoicePermissionState: Equatable, Sendable {
    case unknown
    case authorized
    case deniedSpeech
    case deniedMicrophone
    case unavailable
}

/// Live Japanese/Vietnamese voice-to-text search input backed by Apple `Speech` + `AVAudioEngine`.
/// Audio tap installation and recognition task callbacks run in `nonisolated` static helpers
/// so `@MainActor` assertions never fire on CoreAudio's realtime render thread.
@MainActor
@Observable
public final class VoiceInputService {
    public private(set) var isListening: Bool = false
    public private(set) var transcript: String = ""
    public private(set) var audioLevel: Float = 0
    public private(set) var errorMessage: String?
    public private(set) var permissionState: VoicePermissionState = .unknown
    public var selectedLocale: VoiceLocale = .japanese

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var listeningGeneration: UInt64 = 0

    public init() {}

    public func toggleListening(onTranscript: @escaping @MainActor (String) -> Void) {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening(onTranscript: onTranscript)
            }
        }
    }

    public func switchLocale(_ newLocale: VoiceLocale, onTranscript: @escaping @MainActor (String) -> Void) {
        guard selectedLocale != newLocale else { return }
        let wasListening = isListening
        selectedLocale = newLocale
        if wasListening {
            Task {
                await startListening(onTranscript: onTranscript)
            }
        }
    }

    public func startListening(onTranscript: @escaping @MainActor (String) -> Void) async {
        stopListening()
        listeningGeneration &+= 1
        let generation = listeningGeneration

        errorMessage = nil
        audioLevel = 0

        let speechStatus = await requestSpeechAuthorization()
        guard generation == listeningGeneration else { return }

        guard speechStatus == .authorized else {
            permissionState = .deniedSpeech
            errorMessage = "Kotonou chưa có quyền Nhận diện giọng nói. Hãy bật quyền trong Cài đặt."
            return
        }

        let micGranted = await requestMicrophoneAuthorization()
        guard generation == listeningGeneration else { return }

        guard micGranted else {
            permissionState = .deniedMicrophone
            errorMessage = "Kotonou chưa có quyền sử dụng Micro. Hãy bật quyền Micro trong Cài đặt."
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: selectedLocale.rawValue)),
              recognizer.isAvailable else {
            permissionState = .unavailable
            errorMessage = "Nhận diện giọng nói \(selectedLocale.displayName) hiện chưa khả dụng trên thiết bị."
            return
        }

        permissionState = .authorized

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .defaultToSpeaker]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "Không thể khởi tạo phiên âm thanh: \(error.localizedDescription)"
            return
        }
        #endif

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let outputFormat = inputNode.outputFormat(forBus: 0)
        let inputFormat = inputNode.inputFormat(forBus: 0)

        let tapFormat: AVAudioFormat?
        if outputFormat.sampleRate > 0 && outputFormat.channelCount > 0 {
            tapFormat = outputFormat
        } else if inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 {
            tapFormat = inputFormat
        } else {
            tapFormat = nil
        }

        guard let validFormat = tapFormat else {
            deactivateAudioSessionIfNeeded()
            errorMessage = "Không tìm thấy thiết bị đầu vào âm thanh hợp lệ (sampleRate = 0)."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = false
        }

        self.audioEngine = engine
        self.recognitionRequest = request

        Self.installAudioTap(on: inputNode, format: validFormat, request: request) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.listeningGeneration == generation, self.isListening else { return }
                self.audioLevel = level
            }
        }

        do {
            engine.prepare()
            try engine.start()
            isListening = true
        } catch {
            errorMessage = "Không thể bắt đầu ghi âm: \(error.localizedDescription)"
            stopListening()
            return
        }

        self.recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errMessage in
            Task { @MainActor [weak self] in
                guard let self, self.listeningGeneration == generation else { return }
                if let text, !text.isEmpty {
                    self.transcript = text
                    onTranscript(text)
                }
                if isFinal || errMessage != nil {
                    if let errMessage, self.isListening, self.transcript.isEmpty {
                        self.errorMessage = errMessage
                    }
                    self.stopListening()
                }
            }
        }
    }

    public func stopListening() {
        listeningGeneration &+= 1
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        isListening = false
        audioLevel = 0
        deactivateAudioSessionIfNeeded()
    }

    // MARK: - Permissions

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func requestMicrophoneAuthorization() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
        #endif
    }

    private func deactivateAudioSessionIfNeeded() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    // MARK: - Nonisolated CoreAudio / Speech Helpers

    nonisolated private static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }

            var sumSquares: Float = 0
            let step = max(1, frameLength / 128)
            var count = 0
            var idx = 0
            while idx < frameLength {
                let sample = channelData[idx]
                sumSquares += sample * sample
                count += 1
                idx += step
            }
            let rms = sqrt(sumSquares / Float(max(1, count)))
            let normalized = min(1.0, max(0.0, (rms - 0.008) * 14.0))
            onLevel(normalized)
        }
    }

    nonisolated private static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onResult: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errMessage = error?.localizedDescription
            onResult(text, isFinal, errMessage)
        }
    }
}
