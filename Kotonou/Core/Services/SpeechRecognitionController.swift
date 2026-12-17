@preconcurrency import AVFoundation
import Foundation
import Observation
import OSLog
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

/// Isolated `@Observable` audio level store so ~30Hz microphone metering redraws only the leaf waveform.
@MainActor
@Observable
public final class VoiceMeteringStore {
    public private(set) var audioLevel: Float = 0

    public init() {}

    public func update(level: Float) {
        audioLevel = min(1.0, max(0.0, level))
    }

    public func reset() {
        audioLevel = 0
    }
}

private struct SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

private final class ActivePCMConsumerBox: @unchecked Sendable {
    enum Consumer {
        case sfSpeech(SFSpeechAudioBufferRecognitionRequest)
        case stream(
            continuation: AsyncStream<SendablePCMBuffer>.Continuation,
            converter: AVAudioConverter?,
            targetFormat: AVAudioFormat
        )
    }

    private let lock = NSLock()
    private var consumer: Consumer?
    private var lastMeterUpdateTime: CFAbsoluteTime = 0
    private var onLevel: (@Sendable (Float) -> Void)?

    func setLevelHandler(_ handler: (@Sendable (Float) -> Void)?) {
        lock.lock()
        onLevel = handler
        lock.unlock()
    }

    func setConsumer(_ next: Consumer?) {
        lock.lock()
        let previous = consumer
        consumer = next
        lock.unlock()

        switch previous {
        case .sfSpeech(let req):
            req.endAudio()
        case .stream(let cont, _, _):
            cont.finish()
        case .none:
            break
        }
    }

    func processTapBuffer(_ buffer: AVAudioPCMBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        var levelCallback: (@Sendable (Float) -> Void)?
        var shouldEmitLevel = false

        lock.lock()
        let active = consumer
        if now - lastMeterUpdateTime >= 0.032 {
            lastMeterUpdateTime = now
            shouldEmitLevel = true
            levelCallback = onLevel
        }
        lock.unlock()

        if shouldEmitLevel, let levelCallback {
            let level = Self.computeNormalizedRMS(from: buffer)
            levelCallback(level)
        }

        switch active {
        case .sfSpeech(let request):
            request.append(buffer)
        case .stream(let continuation, let converter, let targetFormat):
            if let prepared = Self.preparePCMBuffer(buffer, converter: converter, targetFormat: targetFormat) {
                continuation.yield(SendablePCMBuffer(buffer: prepared))
            }
        case .none:
            break
        }
    }

    private static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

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
        return min(1.0, max(0.0, (rms - 0.008) * 14.0))
    }

    private static func preparePCMBuffer(
        _ input: AVAudioPCMBuffer,
        converter: AVAudioConverter?,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        if let converter {
            let ratio = targetFormat.sampleRate / max(1, input.format.sampleRate)
            let capacity = AVAudioFrameCount(max(1, Int(ceil(Double(input.frameLength) * ratio)) + 16))
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return nil
            }
            var error: NSError?
            var consumed = false
            converter.convert(to: output, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return input
            }
            if error != nil || output.frameLength == 0 {
                return nil
            }
            return output
        }

        // Deep-copy PCM buffer so CoreAudio tap buffer reuse cannot race the consumer task.
        guard let copy = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength) else {
            return nil
        }
        copy.frameLength = input.frameLength
        if let src = input.floatChannelData, let dst = copy.floatChannelData {
            let channels = Int(input.format.channelCount)
            let bytes = Int(input.frameLength) * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], bytes)
            }
        }
        return copy
    }
}

/// Zero-lag Japanese/Vietnamese streaming speech controller.
/// Keeps a single persistent `AVAudioEngine` input tap running while active so switching `ja-JP` ↔ `vi-VN`
/// swaps only the lightweight recognition consumer, using `SpeechAnalyzer` (`SpeechTranscriber`/`DictationTranscriber`)
/// on iOS/macOS 26+ when installed and falling back transparently to `SFSpeechRecognizer`.
@MainActor
@Observable
public final class SpeechRecognitionController {
    private static let logger = Logger(subsystem: "com.kotonou.app", category: "Speech")

    public private(set) var isListening: Bool = false
    public private(set) var transcript: String = ""
    public private(set) var errorMessage: String?
    public private(set) var permissionState: VoicePermissionState = .unknown
    public var selectedLocale: VoiceLocale = .japanese
    public let meteringStore = VoiceMeteringStore()

    public var generationID: UInt64 { listeningGeneration }

    private var audioEngine: AVAudioEngine?
    private var tapInputFormat: AVAudioFormat?
    private var isEngineRunning = false
    private var recognitionTask: SFSpeechRecognitionTask?
    private var analyzerTask: Task<Void, Never>?
    private var listeningGeneration: UInt64 = 0
    private var finalizedAnalyzerText: String = ""
    private let consumerBox = ActivePCMConsumerBox()

    public init() {}

    public func shouldAcceptTranscript(for generation: UInt64) -> Bool {
        generation == listeningGeneration
    }

    public func toggleListening(onTranscript: @escaping @MainActor (String) -> Void) {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening(onTranscript: onTranscript)
            }
        }
    }

    /// Updates locale and swaps only the active recognition consumer without tearing down `AVAudioEngine`.
    public func switchLocale(_ newLocale: VoiceLocale, onTranscript: @escaping @MainActor (String) -> Void) {
        guard selectedLocale != newLocale else { return }
        let wasListening = isListening
        selectedLocale = newLocale
        listeningGeneration &+= 1
        let generation = listeningGeneration
        transcript = ""
        finalizedAnalyzerText = ""
        errorMessage = nil
        teardownActiveRecognizerOnly()

        guard wasListening, let inputFormat = tapInputFormat, isEngineRunning else {
            return
        }
        Task {
            await attachRecognizer(
                for: newLocale,
                generation: generation,
                inputFormat: inputFormat,
                onTranscript: onTranscript
            )
        }
    }

    public func startListening(onTranscript: @escaping @MainActor (String) -> Void) async {
        listeningGeneration &+= 1
        let generation = listeningGeneration

        errorMessage = nil
        transcript = ""
        finalizedAnalyzerText = ""
        meteringStore.reset()
        teardownActiveRecognizerOnly()

        let speechStatus = await requestSpeechAuthorization()
        guard shouldAcceptTranscript(for: generation) else { return }

        guard speechStatus == .authorized else {
            permissionState = .deniedSpeech
            errorMessage = "Kotonou chưa có quyền Nhận diện giọng nói. Hãy bật quyền trong Cài đặt."
            stopListening()
            return
        }

        let micGranted = await requestMicrophoneAuthorization()
        guard shouldAcceptTranscript(for: generation) else { return }

        guard micGranted else {
            permissionState = .deniedMicrophone
            errorMessage = "Kotonou chưa có quyền Micro. Hãy bật Micro trong Cài đặt."
            stopListening()
            return
        }

        permissionState = .authorized

        let format: AVAudioFormat
        do {
            format = try ensurePersistentEngineRunning()
        } catch {
            Self.logger.error("Audio engine start failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = "Không thể khởi động Micro: \(error.localizedDescription)"
            stopListening()
            return
        }

        guard shouldAcceptTranscript(for: generation) else { return }
        isListening = true
        await attachRecognizer(
            for: selectedLocale,
            generation: generation,
            inputFormat: format,
            onTranscript: onTranscript
        )
    }

    public func stopListening() {
        listeningGeneration &+= 1
        teardownActiveRecognizerOnly()

        if let engine = audioEngine {
            if isEngineRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        tapInputFormat = nil
        isEngineRunning = false
        consumerBox.setLevelHandler(nil)

        isListening = false
        meteringStore.reset()
        deactivateAudioSessionIfNeeded()
    }

    // MARK: - Persistent Engine Management

    private func ensurePersistentEngineRunning() throws -> AVAudioFormat {
        if isEngineRunning, let existingFormat = tapInputFormat {
            return existingFormat
        }

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        let engine = audioEngine ?? AVAudioEngine()
        audioEngine = engine

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(
                domain: "com.kotonou.voice",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Thiết bị âm thanh chưa sẵn sàng."]
            )
        }

        let box = consumerBox
        let meterStore = meteringStore
        box.setLevelHandler { level in
            Task { @MainActor in
                meterStore.update(level: level)
            }
        }

        Self.installPersistentTap(on: inputNode, format: format, box: box)
        engine.prepare()
        try engine.start()
        tapInputFormat = format
        isEngineRunning = true
        return format
    }

    private func teardownActiveRecognizerOnly() {
        consumerBox.setConsumer(nil)
        recognitionTask?.cancel()
        recognitionTask = nil
        analyzerTask?.cancel()
        analyzerTask = nil
    }

    private func attachRecognizer(
        for locale: VoiceLocale,
        generation: UInt64,
        inputFormat: AVAudioFormat,
        onTranscript: @escaping @MainActor (String) -> Void
    ) async {
        guard shouldAcceptTranscript(for: generation) else { return }

        #if canImport(Speech)
        if #available(iOS 26.0, macOS 26.0, *) {
            let startedAnalyzer = await tryStartSpeechAnalyzer(
                locale: locale,
                generation: generation,
                inputFormat: inputFormat,
                onTranscript: onTranscript
            )
            if startedAnalyzer || !shouldAcceptTranscript(for: generation) {
                return
            }
        }
        #endif

        startLegacySFSpeechRecognizer(
            locale: locale,
            generation: generation,
            onTranscript: onTranscript
        )
    }

    // MARK: - iOS/macOS 26+ SpeechAnalyzer Backend

    @available(iOS 26.0, macOS 26.0, *)
    private func tryStartSpeechAnalyzer(
        locale: VoiceLocale,
        generation: UInt64,
        inputFormat: AVAudioFormat,
        onTranscript: @escaping @MainActor (String) -> Void
    ) async -> Bool {
        guard SpeechTranscriber.isAvailable else {
            return false
        }

        let requestedLocale = Locale(identifier: locale.rawValue)
        let module: any SpeechModule

        switch locale {
        case .japanese:
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
                return false
            }
            module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        case .vietnamese:
            guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
                return false
            }
            module = DictationTranscriber(locale: supported, preset: .progressiveShortDictation)
        }

        let status = await AssetInventory.status(forModules: [module])
        guard status == .installed else {
            Self.logger.info("SpeechAnalyzer module not installed for \(locale.rawValue, privacy: .public); falling back to SFSpeechRecognizer")
            return false
        }

        guard shouldAcceptTranscript(for: generation) else { return false }

        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [module],
            considering: inputFormat
        ) ?? inputFormat

        let converter = (targetFormat != inputFormat)
            ? AVAudioConverter(from: inputFormat, to: targetFormat)
            : nil

        guard shouldAcceptTranscript(for: generation) else { return false }

        var streamContinuation: AsyncStream<SendablePCMBuffer>.Continuation?
        let pcmStream = AsyncStream<SendablePCMBuffer>(bufferingPolicy: .bufferingNewest(32)) { cont in
            streamContinuation = cont
        }
        guard let continuation = streamContinuation else { return false }

        consumerBox.setConsumer(.stream(
            continuation: continuation,
            converter: converter,
            targetFormat: targetFormat
        ))

        let inputSequence = AsyncStream<AnalyzerInput> { inputCont in
            let forwarder = Task {
                for await wrapper in pcmStream {
                    guard !Task.isCancelled else { break }
                    inputCont.yield(AnalyzerInput(buffer: wrapper.buffer))
                }
                inputCont.finish()
            }
            inputCont.onTermination = { _ in
                forwarder.cancel()
            }
        }

        let analyzer = SpeechAnalyzer(modules: [module])

        analyzerTask = Task { [weak self] in
            let resultReader = Task {
                do {
                    switch module {
                    case let transcriber as SpeechTranscriber:
                        for try await result in transcriber.results {
                            guard !Task.isCancelled else { break }
                            let text = String(result.text.characters)
                            await self?.deliverAnalyzerChunk(
                                text,
                                isFinal: result.isFinal,
                                generation: generation,
                                onTranscript: onTranscript
                            )
                        }
                    case let dictation as DictationTranscriber:
                        for try await result in dictation.results {
                            guard !Task.isCancelled else { break }
                            let text = String(result.text.characters)
                            await self?.deliverAnalyzerChunk(
                                text,
                                isFinal: result.isFinal,
                                generation: generation,
                                onTranscript: onTranscript
                            )
                        }
                    default:
                        break
                    }
                } catch {
                    Self.logger.notice("SpeechAnalyzer results ended: \(error.localizedDescription, privacy: .public)")
                }
            }

            do {
                try await analyzer.start(inputSequence: inputSequence)
            } catch {
                Self.logger.notice("SpeechAnalyzer failed to start: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { [weak self] in
                    guard let self, self.shouldAcceptTranscript(for: generation) else { return }
                    self.startLegacySFSpeechRecognizer(
                        locale: locale,
                        generation: generation,
                        onTranscript: onTranscript
                    )
                }
            }

            await withTaskCancellationHandler {
                _ = await resultReader.value
            } onCancel: {
                resultReader.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        }

        return true
    }

    // MARK: - Legacy SFSpeechRecognizer Fallback

    private func startLegacySFSpeechRecognizer(
        locale: VoiceLocale,
        generation: UInt64,
        onTranscript: @escaping @MainActor (String) -> Void
    ) {
        guard shouldAcceptTranscript(for: generation) else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale.rawValue)),
              recognizer.isAvailable else {
            errorMessage = "Nhận diện giọng nói (\(locale.displayName)) hiện chưa khả dụng."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        consumerBox.setConsumer(.sfSpeech(request))

        recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errMessage in
            Task { @MainActor [weak self] in
                guard let self, self.shouldAcceptTranscript(for: generation) else { return }
                if let text {
                    self.deliverTranscript(text, isFinal: isFinal, generation: generation, onTranscript: onTranscript)
                }
                if errMessage != nil, !self.isListening {
                    return
                }
                if isFinal {
                    self.stopListening()
                }
            }
        }
    }

    private func deliverAnalyzerChunk(
        _ chunk: String,
        isFinal: Bool,
        generation: UInt64,
        onTranscript: @escaping @MainActor (String) -> Void
    ) {
        guard shouldAcceptTranscript(for: generation) else { return }
        let cleanChunk = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanChunk.isEmpty else { return }

        if isFinal {
            if finalizedAnalyzerText.isEmpty {
                finalizedAnalyzerText = cleanChunk
            } else if selectedLocale == .japanese {
                finalizedAnalyzerText += cleanChunk
            } else {
                finalizedAnalyzerText += " " + cleanChunk
            }
            transcript = finalizedAnalyzerText
        } else {
            if finalizedAnalyzerText.isEmpty {
                transcript = cleanChunk
            } else if selectedLocale == .japanese {
                transcript = finalizedAnalyzerText + cleanChunk
            } else {
                transcript = finalizedAnalyzerText + " " + cleanChunk
            }
        }
        onTranscript(transcript)
    }

    private func deliverTranscript(
        _ text: String,
        isFinal: Bool,
        generation: UInt64,
        onTranscript: @escaping @MainActor (String) -> Void
    ) {
        guard shouldAcceptTranscript(for: generation) else { return }
        transcript = text
        onTranscript(text)
        if isFinal {
            // Stop cleanly on terminal speech end while keeping transcript visible
            stopListening()
        }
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

    // MARK: - Nonisolated CoreAudio / SFSpeech Helpers

    nonisolated private static func installPersistentTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        box: ActivePCMConsumerBox
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            box.processTapBuffer(buffer)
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
