import SwiftUI

public enum StrokePlaybackSpeed: Double, CaseIterable, Identifiable, Sendable {
    case slow = 0.5
    case normal = 1.0
    case fast = 1.5

    public var id: Double { rawValue }

    public var label: String {
        switch self {
        case .slow: return "0.5x"
        case .normal: return "1x"
        case .fast: return "1.5x"
        }
    }

    public var next: StrokePlaybackSpeed {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .normal }
        return all[(idx + 1) % all.count]
    }
}

/// Interactive KanjiVG animated stroke-order player built with `SVGPathParser` and `Path.trim`.
public struct KanjiStrokeAnimationView: View {
    public let strokePaths: [String]
    public var size: CGFloat = 176

    @State private var completedCount: Int = 0
    @State private var activeProgress: CGFloat = 0
    @State private var isPlaying: Bool = false
    @State private var speed: StrokePlaybackSpeed = .normal
    @State private var showStrokeNumbers: Bool = true
    @State private var playbackTask: Task<Void, Never>?

    private let baseStrokeDuration: Double = 0.65

    public init(strokePaths: [String], size: CGFloat = 176) {
        self.strokePaths = strokePaths
        self.size = size
    }

    private var parsedPaths: [Path] {
        let scale = size / 109.0
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        return strokePaths.map { SVGPathParser.parse($0).applying(transform) }
    }

    private var startPoints: [CGPoint?] {
        let scale = size / 109.0
        return strokePaths.map { d in
            SVGPathParser.startPoint(d).map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
        }
    }

    public var body: some View {
        VStack(alignment: .center, spacing: 10) {
            ZStack {
                KotoTheme.washiCanvas

                crosshairGuides

                // Faint guide silhouette of all strokes
                ForEach(Array(parsedPaths.enumerated()), id: \.offset) { _, path in
                    path.stroke(
                        KotoTheme.inkTertiary.opacity(0.28),
                        style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                    )
                }

                // Completed strokes
                ForEach(0..<min(completedCount, parsedPaths.count), id: \.self) { index in
                    parsedPaths[index].stroke(
                        KotoTheme.inkPrimary,
                        style: StrokeStyle(lineWidth: 4.4, lineCap: .round, lineJoin: .round)
                    )
                }

                // Currently animating stroke + glowing calligraphy tip
                if completedCount < parsedPaths.count && activeProgress > 0 {
                    let trimmed = parsedPaths[completedCount].trimmedPath(from: 0, to: activeProgress)
                    trimmed.stroke(
                        KotoTheme.aizomeIndigo,
                        style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                    )
                    if let tip = trimmed.currentPoint {
                        Circle()
                            .fill(KotoTheme.aizomeIndigo.opacity(0.32))
                            .frame(width: 14, height: 14)
                            .position(tip)
                        Circle()
                            .fill(KotoTheme.aizomeIndigo)
                            .frame(width: 6, height: 6)
                            .position(tip)
                    }
                }

                // Optional stroke numbers
                if showStrokeNumbers {
                    ForEach(Array(startPoints.enumerated()), id: \.offset) { idx, point in
                        if let point {
                            Text("\(idx + 1)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(idx == completedCount && isPlaying ? .white : KotoTheme.inkSecondary)
                                .padding(3)
                                .background(
                                    Circle()
                                        .fill(idx == completedCount && isPlaying ? KotoTheme.aizomeIndigo : KotoTheme.washiSubtleSurface)
                                )
                                .position(
                                    x: min(max(point.x - 6, 10), size - 10),
                                    y: min(max(point.y - 6, 10), size - 10)
                                )
                        }
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(KotoTheme.washiBorder, lineWidth: 1.0)
            )
            .onTapGesture {
                togglePlayPause()
            }

            controlsBar
        }
        .onAppear {
            resetToAllVisible()
        }
        .onChange(of: strokePaths) { _, _ in
            stopPlayback()
            resetToAllVisible()
        }
        .onDisappear {
            stopPlayback()
        }
    }

    private var crosshairGuides: some View {
        Canvas { context, canvasSize in
            let midX = canvasSize.width / 2
            let midY = canvasSize.height / 2
            var guide = Path()
            guide.move(to: CGPoint(x: midX, y: 8))
            guide.addLine(to: CGPoint(x: midX, y: canvasSize.height - 8))
            guide.move(to: CGPoint(x: 8, y: midY))
            guide.addLine(to: CGPoint(x: canvasSize.width - 8, y: midY))
            context.stroke(
                guide,
                with: .color(KotoTheme.washiBorder),
                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
            )
        }
    }

    private var controlsBar: some View {
        AdaptiveGlassContainer(spacing: 6) {
            HStack(spacing: 10) {
                Button(action: stepPrevious) {
                    Image(systemName: "backward.frame.fill")
                }
                .disabled(strokePaths.isEmpty || (completedCount == 0 && activeProgress == 0))
                .help("Nét trước")

                Button(action: togglePlayPause) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 16)
                }
                .disabled(strokePaths.isEmpty)
                .help(isPlaying ? "Tạm dừng" : "Phát thứ tự nét")

                Button(action: stepNext) {
                    Image(systemName: "forward.frame.fill")
                }
                .disabled(strokePaths.isEmpty || completedCount >= strokePaths.count)
                .help("Nét tiếp theo")

                Button(action: replay) {
                    Image(systemName: "arrow.counterclockwise")
                }
                .disabled(strokePaths.isEmpty)
                .help("Phát lại từ đầu")

                Divider()
                    .frame(height: 16)

                Button {
                    speed = speed.next
                } label: {
                    Text(speed.label)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 32)
                }
                .help("Tốc độ phát")

                Button {
                    showStrokeNumbers.toggle()
                } label: {
                    Image(systemName: showStrokeNumbers ? "number.circle.fill" : "number.circle")
                }
                .help("Hiện/Ẩn số thứ tự nét")

                Spacer(minLength: 4)

                Text("\(min(completedCount + (activeProgress > 0 ? 1 : 0), strokePaths.count))/\(strokePaths.count)")
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .foregroundStyle(KotoTheme.inkPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(KotoTheme.washiSubtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(KotoTheme.washiBorder, lineWidth: 0.6)
            )
        }
    }

    // MARK: - Playback Controls

    private func resetToAllVisible() {
        completedCount = strokePaths.count
        activeProgress = 0
        isPlaying = false
    }

    private func togglePlayPause() {
        if isPlaying {
            pausePlayback()
        } else {
            if completedCount >= strokePaths.count {
                completedCount = 0
                activeProgress = 0
            }
            startPlayback()
        }
    }

    private func replay() {
        stopPlayback()
        completedCount = 0
        activeProgress = 0
        startPlayback()
    }

    private func stepPrevious() {
        pausePlayback()
        if activeProgress > 0 {
            activeProgress = 0
        } else if completedCount > 0 {
            completedCount -= 1
        }
    }

    private func stepNext() {
        pausePlayback()
        if completedCount < strokePaths.count {
            activeProgress = 0
            completedCount += 1
        }
    }

    private func pausePlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
    }

    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
    }

    private func startPlayback() {
        guard !strokePaths.isEmpty else { return }
        playbackTask?.cancel()
        isPlaying = true

        playbackTask = Task { @MainActor in
            let frameStepNs: UInt64 = 16_666_667 // ~60 fps
            let dt = 1.0 / 60.0

            while !Task.isCancelled && completedCount < strokePaths.count {
                let delta = CGFloat(dt * speed.rawValue / baseStrokeDuration)
                activeProgress += delta

                if activeProgress >= 1.0 {
                    activeProgress = 0
                    completedCount += 1
                    if completedCount < strokePaths.count {
                        // Brief pause between strokes for visual clarity
                        let pauseNs = UInt64(140_000_000 / speed.rawValue)
                        try? await Task.sleep(nanoseconds: pauseNs)
                    }
                } else {
                    try? await Task.sleep(nanoseconds: frameStepNs)
                }
            }

            if !Task.isCancelled {
                activeProgress = 0
                isPlaying = false
            }
        }
    }
}
