import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Dedicated Liquid Glass voice search sheet with real-time audio meter,
/// Japanese/Vietnamese locale toggle, live partial transcript, and permission recovery.
public struct VoiceInputSheetView: View {
    public let onComplete: (String) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(SpeechService.self) private var speechService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var localTranscript = ""

    public init(onComplete: @escaping (String) -> Void) {
        self.onComplete = onComplete
    }

    private var voiceService: VoiceInputService {
        dependencies.voiceInputService
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                localePicker

                Spacer(minLength: 4)

                if voiceService.permissionState == .deniedSpeech || voiceService.permissionState == .deniedMicrophone {
                    permissionDeniedCard
                } else {
                    recordingMeterSection
                }

                transcriptCard

                if let errorMessage = voiceService.errorMessage,
                   voiceService.permissionState != .deniedSpeech,
                   voiceService.permissionState != .deniedMicrophone {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(KotoTheme.hanVietAccent)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }

                Spacer(minLength: 4)

                actionControlsDock
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LiquidGlassBackdrop())
            .navigationTitle("Tìm bằng giọng nói")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        voiceService.stopListening()
                        dismiss()
                    }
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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 380, minHeight: 420)
        #endif
    }

    // MARK: - Subviews

    private var localePicker: some View {
        Picker("Ngôn ngữ nhận diện", selection: Binding(
            get: { voiceService.selectedLocale },
            set: { newLocale in
                localTranscript = ""
                voiceService.switchLocale(newLocale) { text in
                    localTranscript = text
                }
            }
        )) {
            ForEach(VoiceLocale.allCases) { locale in
                Text(locale.displayName).tag(locale)
            }
        }
        .pickerStyle(.segmented)
    }

    private var recordingMeterSection: some View {
        let level = CGFloat(voiceService.audioLevel)
        let active = voiceService.isListening

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (active ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo).opacity(0.24 + level * 0.25),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 12,
                            endRadius: 58
                        )
                    )
                    .frame(width: 112, height: 112)
                    .scaleEffect(active ? (1.0 + level * 0.25) : 0.92)
                    .animation(reduceMotion ? nil : .spring(duration: 0.16), value: level)

                Image(systemName: active ? "waveform.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(active ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo)
                    .symbolEffect(.pulse.byLayer, isActive: active && !reduceMotion)
            }

            HStack(spacing: 5) {
                ForEach(0..<11, id: \.self) { idx in
                    let centerDist = abs(CGFloat(idx) - 5.0) / 5.0
                    let barScale = max(0.18, (1.0 - centerDist * 0.55) * (active ? (0.25 + level * 0.95) : 0.15))
                    Capsule()
                        .fill(active ? KotoTheme.aizomeIndigo : KotoTheme.inkTertiary)
                        .frame(width: 4, height: 34 * barScale)
                        .animation(reduceMotion ? nil : .spring(duration: 0.14), value: level)
                }
            }
            .frame(height: 36)

            Text(active ? voiceService.selectedLocale.hintText : "Chạm Micro bên dưới để bắt đầu nói")
                .font(.caption.weight(.medium))
                .foregroundStyle(KotoTheme.inkSecondary)
                .multilineTextAlignment(.center)
        }
    }

    private var permissionDeniedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 40))
                .foregroundStyle(KotoTheme.hanVietAccent)

            Text(voiceService.permissionState == .deniedMicrophone ? "Chưa cấp quyền Micro" : "Chưa cấp quyền Nhận diện giọng nói")
                .font(.headline)
                .foregroundStyle(KotoTheme.inkPrimary)

            Text(voiceService.errorMessage ?? "Hãy mở Cài đặt để cho phép KotoVN sử dụng Micro và Nhận diện giọng nói.")
                .font(.subheadline)
                .foregroundStyle(KotoTheme.inkSecondary)
                .multilineTextAlignment(.center)

            Button {
                openSystemSettings()
            } label: {
                Label("Mở Cài đặt", systemImage: "gear")
                    .font(.subheadline.weight(.semibold))
            }
            .adaptiveGlassButtonStyle(prominent: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .liquidGlassCard(cornerRadius: 16, tint: KotoTheme.hanVietAccent)
    }

    private var transcriptCard: some View {
        let shown = localTranscript.isEmpty ? voiceService.transcript : localTranscript
        return VStack(alignment: .leading, spacing: 6) {
            Text("Nội dung nhận diện")
                .font(.caption.weight(.semibold))
                .foregroundStyle(KotoTheme.inkSecondary)
            Text(shown.isEmpty ? "..." : shown)
                .font(.title3.weight(.semibold))
                .foregroundStyle(shown.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .padding(14)
        .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
        )
    }

    private var actionControlsDock: some View {
        let finalQuery = (localTranscript.isEmpty ? voiceService.transcript : localTranscript)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return AdaptiveGlassContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    HapticService.selection()
                    if voiceService.isListening {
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
                    Label(
                        voiceService.isListening ? "Dừng" : "Nghe lại",
                        systemImage: voiceService.isListening ? "stop.fill" : "mic.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .adaptiveGlassButtonStyle()

                Button {
                    HapticService.selection()
                    voiceService.stopListening()
                    if !finalQuery.isEmpty {
                        onComplete(finalQuery)
                    }
                    dismiss()
                } label: {
                    Label("Tìm ngay", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .adaptiveGlassButtonStyle(prominent: true)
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
