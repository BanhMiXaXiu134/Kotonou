import AVFoundation
import CryptoKit
import Foundation
import Observation

public enum TTSEngineMode: String, CaseIterable, Identifiable, Sendable {
    case neuralCached
    case appleOffline

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .neuralCached: return "Giọng Neural tự nhiên (lưu cache)"
        case .appleOffline: return "Chỉ dùng giọng Apple Offline"
        }
    }
}

public enum SpeechSpeedPreset: String, CaseIterable, Identifiable, Sendable {
    case slow
    case natural
    case fast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .slow: return "0.75x Chậm"
        case .natural: return "1.0x Tự nhiên"
        case .fast: return "1.15x Nhanh"
        }
    }

    /// Mapped strictly around `AVSpeechUtteranceDefaultSpeechRate` (0.50), clamped <= 0.62.
    public var appleUtteranceRate: Float {
        switch self {
        case .slow: return 0.40
        case .natural: return 0.50
        case .fast: return 0.56
        }
    }

    public var neuralPlaybackRate: Float {
        switch self {
        case .slow: return 0.78
        case .natural: return 1.00
        case .fast: return 1.15
        }
    }
}

public struct JapaneseVoiceOption: Identifiable, Hashable, Sendable {
    public let identifier: String
    public let name: String
    public let language: String
    public let qualityRawValue: Int

    public var id: String { identifier }

    public var qualityBadge: String {
        if qualityRawValue >= AVSpeechSynthesisVoiceQuality.premium.rawValue {
            return "Premium"
        }
        if qualityRawValue >= AVSpeechSynthesisVoiceQuality.enhanced.rawValue {
            return "Nâng cao"
        }
        return "Tiêu chuẩn"
    }

    public var isEnhancedOrPremium: Bool {
        qualityRawValue >= AVSpeechSynthesisVoiceQuality.enhanced.rawValue
    }

    public var pickerLabel: String {
        "\(name) • \(qualityBadge)"
    }
}

/// Two-tier Japanese Text-to-Speech service:
/// - Tier 1: Natural Japanese neural audio cached permanently in `Library/Caches/Kotonou_TTS/<sha256>.mp3`
///   played via `AVAudioPlayer` (`enableRate = true`, 2.0s network timeout).
/// - Tier 2: Filtered Apple `AVSpeechSynthesizer` (zero Eloquence/novelty voices, `Siri > Kyoko/Otoya/Hattori/O-Ren`,
///   rate calibrated around `0.50`, Kanji-preserved pitch accent).
@MainActor
@Observable
public final class SpeechService: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    public static let engineModeKey = "ttsEngineMode"
    public static let voiceIdentifierKey = "ttsVoiceIdentifier"
    public static let speedPresetKey = "ttsSpeedPreset"

    public private(set) var isSpeaking: Bool = false
    public private(set) var currentlySpeakingText: String?
    public private(set) var availableJapaneseVoices: [JapaneseVoiceOption] = []
    public private(set) var cachedClipCount: Int = 0
    public private(set) var cachedBytes: Int64 = 0

    /// Alias preserved for callers referencing `currentText`.
    public var currentText: String? { currentlySpeakingText }

    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var fetchTask: Task<Void, Never>?
    private var playbackGeneration: UInt64 = 0

    nonisolated private static let blacklistedVoiceTokens: [String] = [
        "eloquence", "eddy", "flo", "grandma", "grandpa", "reed",
        "rocko", "sandy", "shelley", "superstar", "zarvox", "whisper",
        "trinoids", "bells", "boing", "albert", "bubbles", "cellos",
        "jester", "organ", "wobble", "bahh", "bad", "good", "pipe",
        "kathy", "fred", "ralph", "junior", "princess"
    ]

    nonisolated private static let preferredNaturalNames = ["siri", "kyoko", "otoya", "hattori", "o-ren"]

    private static let ambiguousHomographs: Set<String> = [
        "日本", "見合い", "十分", "一日", "上手", "下手", "昨日", "今日", "明日", "大人"
    ]

    private static let neuralTTSSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 2.0
        config.timeoutIntervalForResource = 3.0
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    public init(autoWarmUp: Bool = true) {
        super.init()
        synthesizer.delegate = self
        if autoWarmUp {
            warmUp()
        }
    }

    public func warmUp() {
        refreshCacheStats()
        Task.detached(priority: .utility) { [weak self] in
            let voices = Self.scanAvailableVoices()
            await MainActor.run {
                self?.availableJapaneseVoices = voices
            }
        }
    }

    public func refreshAvailableVoices() {
        availableJapaneseVoices = Self.scanAvailableVoices()
    }

    nonisolated private static func scanAvailableVoices() -> [JapaneseVoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                guard voice.language.lowercased().hasPrefix("ja") else { return false }
                let lowerName = voice.name.lowercased()
                let lowerID = voice.identifier.lowercased()
                return !blacklistedVoiceTokens.contains { token in
                    lowerName.contains(token) || lowerID.contains(token)
                }
            }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                let lRank = preferredNameRank(lhs.name)
                let rRank = preferredNameRank(rhs.name)
                if lRank != rRank {
                    return lRank < rRank
                }
                return lhs.name < rhs.name
            }
            .map { v in
                JapaneseVoiceOption(
                    identifier: v.identifier,
                    name: v.name,
                    language: v.language,
                    qualityRawValue: v.quality.rawValue
                )
            }
    }

    public var hasEnhancedOrPremiumVoiceInstalled: Bool {
        availableJapaneseVoices.contains(where: \.isEnhancedOrPremium)
    }

    public var selectedEngineMode: TTSEngineMode {
        let raw = UserDefaults.standard.string(forKey: Self.engineModeKey) ?? TTSEngineMode.neuralCached.rawValue
        return TTSEngineMode(rawValue: raw) ?? .neuralCached
    }

    public var selectedSpeedPreset: SpeechSpeedPreset {
        let raw = UserDefaults.standard.string(forKey: Self.speedPresetKey) ?? SpeechSpeedPreset.natural.rawValue
        return SpeechSpeedPreset(rawValue: raw) ?? .natural
    }

    public func isSpeaking(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSpeaking && !trimmed.isEmpty && currentlySpeakingText == trimmed
    }

    /// Speaks a vocabulary entry preserving natural Kanji lexical pitch accent;
    /// falls back to explicit Kana reading only for ambiguous homographs or Kana-only words.
    public func speakVocab(_ entry: VocabEntry) {
        let target: String
        if entry.headword.isEmpty || (Self.ambiguousHomographs.contains(entry.headword) && !entry.reading.isEmpty) {
            target = entry.reading
        } else {
            target = entry.headword
        }
        speak(target)
    }

    public func speakSentence(_ sentence: String) {
        speak(sentence)
    }

    public func speakKanji(_ entry: KanjiEntry) {
        let target = entry.onyomi.first ?? entry.kunyomi.first ?? entry.literal
        speak(target)
    }

    /// Plays Japanese speech using Tier 1 (neural + persistent disk cache) with immediate 2.0s-bounded
    /// offline fallback to Tier 2 (`AVSpeechSynthesizer`). Calling with the currently active text stops playback.
    public func speak(_ text: String, rate: Float? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isSpeaking && currentlySpeakingText == trimmed {
            stop()
            return
        }

        stopPlaybackOnly()
        playbackGeneration &+= 1
        let gen = playbackGeneration

        #if os(iOS)
        configureAudioSession()
        #endif

        currentlySpeakingText = trimmed
        isSpeaking = true

        if selectedEngineMode == .appleOffline {
            speakWithAppleSynthesizer(trimmed, rate: rate, generation: gen)
            return
        }

        if let cacheURL = cachedFileURL(for: trimmed),
           FileManager.default.fileExists(atPath: cacheURL.path),
           playCachedAudio(at: cacheURL, text: trimmed, rate: rate, generation: gen) {
            return
        }

        fetchTask = Task { [weak self] in
            guard let self else { return }
            if let fetchedURL = await Self.fetchAndCacheNeuralAudio(text: trimmed) {
                guard !Task.isCancelled, gen == self.playbackGeneration else { return }
                self.refreshCacheStats()
                if self.playCachedAudio(at: fetchedURL, text: trimmed, rate: rate, generation: gen) {
                    return
                }
            }
            guard !Task.isCancelled, gen == self.playbackGeneration else { return }
            self.speakWithAppleSynthesizer(trimmed, rate: rate, generation: gen)
        }
    }

    public func stop() {
        playbackGeneration &+= 1
        stopPlaybackOnly()
        isSpeaking = false
        currentlySpeakingText = nil
    }

    public func refreshCacheStats() {
        Task.detached(priority: .utility) { [weak self] in
            let (count, bytes) = Self.computeCacheStats()
            await MainActor.run {
                self?.cachedClipCount = count
                self?.cachedBytes = bytes
            }
        }
    }

    nonisolated private static func computeCacheStats() -> (count: Int, bytes: Int64) {
        guard let dir = sharedCacheDirectoryURL() else { return (0, 0) }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var total: Int64 = 0
        for file in files {
            if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                total += Int64(size)
            }
        }
        return (files.count, total)
    }

    nonisolated private static func evictTTSCacheIfNeeded(
        maxBytes: Int64 = 40 * 1024 * 1024,
        targetBytes: Int64 = 80 * 1024 * 1024
    ) {
        guard let dir = sharedCacheDirectoryURL() else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var total: Int64 = 0
        for file in files {
            let rv = try? file.resourceValues(forKeys: Set(keys))
            let size = Int64(rv?.fileSize ?? 0)
            let mtime = rv?.contentModificationDate ?? .distantPast
            total += size
            entries.append((file, size, mtime))
        }
        guard total > maxBytes else { return }
        entries.sort { $0.mtime < $1.mtime }
        for item in entries {
            try? FileManager.default.removeItem(at: item.url)
            total -= item.size
            if total <= targetBytes { break }
        }
    }

    public func clearTTSCache() {
        guard let dir = cacheDirectoryURL() else { return }
        try? FileManager.default.removeItem(at: dir)
        refreshCacheStats()
    }

    // MARK: - Private Playback & Tier 1 Cache

    private func stopPlaybackOnly() {
        fetchTask?.cancel()
        fetchTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func playCachedAudio(at url: URL, text: String, rate: Float?, generation: UInt64) -> Bool {
        guard generation == playbackGeneration else { return false }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.enableRate = true
            let speedRate = rate ?? selectedSpeedPreset.neuralPlaybackRate
            player.rate = max(0.5, min(1.6, speedRate))
            guard player.prepareToPlay(), player.play() else {
                return false
            }
            audioPlayer = player
            currentlySpeakingText = text
            isSpeaking = true
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    private func speakWithAppleSynthesizer(_ text: String, rate: Float?, generation: UInt64) {
        guard generation == playbackGeneration else { return }
        let rawRate = rate ?? selectedSpeedPreset.appleUtteranceRate
        let clampedRate = max(0.35, min(0.62, rawRate))

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = resolvedAppleVoice()
        utterance.rate = clampedRate
        utterance.pitchMultiplier = 1.0

        currentlySpeakingText = text
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    private func resolvedAppleVoice() -> AVSpeechSynthesisVoice? {
        if availableJapaneseVoices.isEmpty {
            refreshAvailableVoices()
        }
        let storedID = UserDefaults.standard.string(forKey: Self.voiceIdentifierKey) ?? ""
        if !storedID.isEmpty,
           availableJapaneseVoices.contains(where: { $0.identifier == storedID }),
           let custom = AVSpeechSynthesisVoice(identifier: storedID) {
            return custom
        }
        if let bestID = availableJapaneseVoices.first?.identifier,
           let best = AVSpeechSynthesisVoice(identifier: bestID) {
            return best
        }
        return AVSpeechSynthesisVoice(language: "ja-JP")
    }

    nonisolated private static func preferredNameRank(_ name: String) -> Int {
        let lower = name.lowercased()
        for (idx, keyword) in preferredNaturalNames.enumerated() where lower.contains(keyword) {
            return idx
        }
        return preferredNaturalNames.count
    }

    private func cacheDirectoryURL() -> URL? {
        Self.sharedCacheDirectoryURL()
    }

    nonisolated private static func sharedCacheDirectoryURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Kotonou_TTS", isDirectory: true)
    }

    nonisolated private static func cacheURL(for text: String) -> URL? {
        guard let dir = sharedCacheDirectoryURL() else { return nil }
        let digest = SHA256.hash(data: Data(text.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(hex).mp3")
    }

    private func cachedFileURL(for text: String) -> URL? {
        Self.cacheURL(for: text)
    }

    nonisolated private static func fetchAndCacheNeuralAudio(text: String) async -> URL? {
        guard text.count <= 240,
              let destURL = cacheURL(for: text),
              var components = URLComponents(string: "https://translate.google.com/translate_tts") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "ie", value: "UTF-8"),
            URLQueryItem(name: "tl", value: "ja"),
            URLQueryItem(name: "client", value: "tw-ob"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await neuralTTSSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  data.count > 256 else {
                return nil
            }
            let dir = destURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: destURL, options: .atomic)
            evictTTSCacheIfNeeded()
            return destURL
        } catch {
            return nil
        }
    }

    #if os(iOS)
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }
    #endif

    // MARK: - AVAudioPlayerDelegate

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.audioPlayer, ObjectIdentifier(current) == playerID {
                self.audioPlayer = nil
                self.isSpeaking = false
                self.currentlySpeakingText = nil
            }
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.audioPlayer, ObjectIdentifier(current) == playerID {
                self.audioPlayer = nil
                self.isSpeaking = false
                self.currentlySpeakingText = nil
            }
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        let finishedText = utterance.speechString
        Task { @MainActor in
            if self.currentlySpeakingText == finishedText && self.audioPlayer == nil {
                self.isSpeaking = false
                self.currentlySpeakingText = nil
            }
        }
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        let canceledText = utterance.speechString
        Task { @MainActor in
            if self.currentlySpeakingText == canceledText && self.audioPlayer == nil {
                self.isSpeaking = false
                self.currentlySpeakingText = nil
            }
        }
    }
}
