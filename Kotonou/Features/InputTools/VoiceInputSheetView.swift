import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Compact tactile Voice Search sheet sized cleanly (`height(440)` / `large`)
/// with zero bottom-corner clipping on any iPhone screen.
public struct VoiceInputSheetView: View {
    public let onComplete: (String) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var localTranscript = ""
    @State private var hapticPulse = 0
    @Namespace private var localeNamespace

    public init(onComplete: @escaping (String) -> Void) {
        self.onComplete = onComplete
    }

    private var voiceService: VoiceInputService {
        dependencies.voiceInputService
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                localePicker

                if voiceService.permissionState == .deniedSpeech || voiceService.permissionState == .deniedMicrophone {
                    permissionDeniedCard
                } else {
                    VoiceWaveformView(
                        meteringStore: voiceService.meteringStore,
                        isListening: voiceService.isListening,
                        hintText: voiceService.selectedLocale.hintText
                    )
                }

                scrollableTranscriptBox

                if let errorMessage = voiceService.errorMessage,
                   voiceService.permissionState != .deniedSpeech,
                   voiceService.permissionState != .deniedMicrophone {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.hanVietAccent)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                actionControlsDock
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Tìm bằng giọng nói")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: hapticPulse)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        voiceService.stopListening()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .frame(width: 30, height: 30)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("Đóng")
                }
            }
            .task {
                speechService.stop()
                localTranscript = ""
                await voiceService.startListening { text in
                    localTranscript = text
                }
            }
            .onDisappear {
                voiceService.stopListening()
            }
        }
        #if os(iOS)
        .presentationDetents([.height(440), .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 380, minHeight: 420)
        #endif
    }

    // MARK: - Subviews

    private var localePicker: some View {
        AdaptiveGlassContainer(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(VoiceLocale.allCases) { locale in
                    let isSelected = voiceService.selectedLocale == locale
                    Button {
                        guard !isSelected else { return }
                        hapticPulse += 1
                        localTranscript = ""
                        withAnimation(reduceMotion ? nil : Motion.safariSnappy) {
                            voiceService.switchLocale(locale) { text in
                                localTranscript = text
                            }
                        }
                    } label: {
                        Text(locale.displayName)
                            .font(.caption.weight(isSelected ? .bold : .semibold))
                            .foregroundStyle(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.clear)
                                        .liquidGlassCapsule(
                                            tint: KotoTheme.aizomeIndigo.opacity(0.18),
                                            interactive: true
                                        )
                                        .adaptiveGlassEffectID("voiceLocale", in: localeNamespace)
                                }
                            }
                    }
                    .buttonStyle(.tactile)
                }
            }
            .padding(4)
            .background(KotoTheme.editorialSubtleSurface, in: Capsule())
        }
        .animation(reduceMotion ? nil : Motion.safariSnappy, value: voiceService.selectedLocale)
    }

    private var permissionDeniedCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 32))
                .foregroundStyle(KotoTheme.hanVietAccent)

            Text(voiceService.permissionState == .deniedMicrophone ? "Chưa cấp quyền Micro" : "Chưa cấp quyền Nhận diện giọng nói")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.inkPrimary)

            Text(voiceService.errorMessage ?? "Hãy mở Cài đặt để cho phép Kotonou sử dụng Micro và Nhận diện giọng nói.")
                .font(.caption)
                .foregroundStyle(KotoTheme.inkSecondary)
                .multilineTextAlignment(.center)

            Button {
                openSystemSettings()
            } label: {
                Label("Mở Cài đặt", systemImage: "gear")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white, cornerRadius: 10))
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .nintendoCard(cornerRadius: 16)
    }

    private var scrollableTranscriptBox: some View {
        let shown = localTranscript.isEmpty ? voiceService.transcript : localTranscript
        return VStack(alignment: .leading, spacing: 6) {
            Text("Nội dung nhận diện")
                .font(.caption.weight(.bold))
                .foregroundStyle(KotoTheme.inkSecondary)

            ScrollView {
                Text(shown.isEmpty ? "Đang lắng nghe..." : shown)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(shown.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 84, maxHeight: 120)
        }
        .padding(12)
        .nintendoCard(cornerRadius: 16)
    }

    private var actionControlsDock: some View {
        let finalQuery = (localTranscript.isEmpty ? voiceService.transcript : localTranscript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let active = voiceService.isListening

        return AdaptiveGlassContainer(spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    hapticPulse += 1
                    HapticService.impact(.medium)
                    if active {
                        voiceService.stopListening()
                    } else {
                        speechService.stop()
                        localTranscript = ""
                        Task {
                            await voiceService.startListening { text in
                                localTranscript = text
                            }
                        }
                    }
                } label: {
                    Image(systemName: active ? "stop.fill" : "mic.fill")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(KotoTheme.hanVietAccent.opacity(0.9), in: Circle())
                        .liquidGlassCircle(tint: KotoTheme.hanVietAccent, interactive: true)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel(active ? "Dừng ghi âm" : "Bắt đầu ghi âm")

                Button {
                    hapticPulse += 1
                    HapticService.selection()
                    voiceService.stopListening()
                    if !finalQuery.isEmpty {
                        onComplete(finalQuery)
                    }
                    dismiss()
                } label: {
                    Label("Tìm ngay", systemImage: "magnifyingglass")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            finalQuery.isEmpty ? KotoTheme.inkTertiary.opacity(0.45) : KotoTheme.aizomeIndigo.opacity(0.9),
                            in: Capsule()
                        )
                        .liquidGlassPill(
                            tint: finalQuery.isEmpty ? nil : KotoTheme.aizomeIndigo,
                            interactive: !finalQuery.isEmpty
                        )
                }
                .buttonStyle(.tactile)
                .disabled(finalQuery.isEmpty)
            }
        }
    }

    private func openSystemSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            openURL(url)
        }
        #endif
    }
}

/// Leaf waveform view observing only `VoiceMeteringStore` so ~30Hz level updates never redraw the outer sheet.
private struct VoiceWaveformView: View {
    let meteringStore: VoiceMeteringStore
    let isListening: Bool
    let hintText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = CGFloat(meteringStore.audioLevel)

        VStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(0..<13, id: \.self) { idx in
                    let centerDist = abs(CGFloat(idx) - 6.0) / 6.0
                    let barScale = max(0.18, (1.0 - centerDist * 0.58) * (isListening ? (0.28 + level * 0.95) : 0.16))
                    Capsule()
                        .fill(isListening ? KotoTheme.hanVietAccent : KotoTheme.inkTertiary)
                        .frame(width: 4.5, height: 28 * barScale)
                        .animation(reduceMotion ? nil : .spring(duration: 0.14), value: level)
                }
            }
            .frame(height: 30)

            Text(isListening ? hintText : "Bấm nút Micro bên dưới để nói")
                .font(.caption.weight(.medium))
                .foregroundStyle(KotoTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}
