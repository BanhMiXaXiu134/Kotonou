import SwiftUI

/// Okami-inspired velocity-sensitive calligraphy drawing pad for offline Kanji & compound lookup.
/// Disables sheet swipe-to-dismiss on iOS so vertical downward pen strokes are never hijacked.
public struct HandwritingCanvasView: View {
    public let onSelectKanji: (String) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct InkSample {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    @State private var composedText: String = ""
    @State private var strokes: [[InkSample]] = []
    @State private var currentStroke: [InkSample] = []
    @State private var candidates: [KanjiEntry] = []
    @State private var recognizer: KanjiHandwritingRecognizer?
    @State private var isEngineLoading = true
    @State private var recognitionTask: Task<Void, Never>?
    @State private var actionPulse = 0

    public init(onSelectKanji: @escaping (String) -> Void) {
        self.onSelectKanji = onSelectKanji
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                composerBar

                candidateStrip

                GeometryReader { geo in
                    let side = max(180, min(geo.size.width, geo.size.height, 340))
                    ZStack {
                        KotoTheme.editorialSurface

                        SeigaihaPatternView(opacity: 0.03)

                        genkouyoushiGuide

                        Canvas { context, _ in
                            for stroke in strokes {
                                drawCalligraphyStroke(stroke, in: &context, color: KotoTheme.inkPrimary, activeTip: false)
                            }
                            if !currentStroke.isEmpty {
                                drawCalligraphyStroke(currentStroke, in: &context, color: KotoTheme.aizomeIndigo, activeTip: true)
                            }
                        }
                        .frame(width: side, height: side)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    let clamped = CGPoint(
                                        x: max(0, min(side, value.location.x)),
                                        y: max(0, min(side, value.location.y))
                                    )
                                    currentStroke.append(
                                        InkSample(point: clamped, timestamp: value.time.timeIntervalSinceReferenceDate)
                                    )
                                }
                                .onEnded { _ in
                                    if !currentStroke.isEmpty {
                                        strokes.append(currentStroke)
                                        currentStroke = []
                                        scheduleRecognition()
                                    }
                                }
                        )

                        if strokes.isEmpty && currentStroke.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "pencil.and.scribble")
                                    .font(.title2)
                                    .foregroundStyle(KotoTheme.inkTertiary)
                                Text(composedText.isEmpty ? "Vẽ từng nét hoặc viết liền chữ Hán" : "Vẽ tiếp chữ tiếp theo")
                                    .font(.subheadline)
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.2)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: 340)

                controlsDock
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LiquidGlassBackdrop())
            .navigationTitle("Viết tay Hán tự")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: actionPulse)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
            .task {
                if recognizer == nil {
                    isEngineLoading = true
                    let loaded = await dependencies.handwritingRecognizer()
                    recognizer = loaded
                    isEngineLoading = false
                    if !strokes.isEmpty {
                        scheduleRecognition()
                    }
                } else {
                    isEngineLoading = false
                }
            }
        }
        .interactiveDismissDisabled(true)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 540)
        #endif
    }

    // MARK: - Multi-Kanji Composer Bar

    private var composerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if composedText.isEmpty {
                    Text("Chạm gợi ý bên dưới để ghép từ (vd: 委員会)")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkTertiary)
                        .lineLimit(1)
                } else {
                    Text(composedText)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !composedText.isEmpty {
                    Button {
                        actionPulse += 1
                        HapticService.impact(.light)
                        composedText.removeLast()
                    } label: {
                        Image(systemName: "delete.left")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xóa một ký tự")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 0.8)
            )

            Button {
                let target = !composedText.isEmpty ? composedText : (candidates.first?.literal ?? "")
                guard !target.isEmpty else { return }
                actionPulse += 1
                HapticService.selection()
                onSelectKanji(target)
                dismiss()
            } label: {
                Text("Tra cứu")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 6)
            }
            .adaptiveGlassButtonStyle(prominent: true)
            .disabled(composedText.isEmpty && candidates.isEmpty)
        }
    }

    // MARK: - Candidate Strip

    private var candidateStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if candidates.isEmpty {
                        HStack(spacing: 8) {
                            if isEngineLoading && !strokes.isEmpty {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(
                                strokes.isEmpty
                                    ? "Gợi ý Hán tự & Âm Hán-Việt sẽ hiện tại đây"
                                    : (isEngineLoading ? "Đang nạp dữ liệu nét..." : "Không tìm thấy nét phù hợp")
                            )
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 6)
                    } else {
                        ForEach(candidates) { kanji in
                            Button {
                                actionPulse += 1
                                HapticService.selection()
                                composedText.append(kanji.literal)
                                clearCanvasOnly()
                            } label: {
                                VStack(spacing: 2) {
                                    Text(kanji.literal)
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(KotoTheme.aizomeIndigo)
                                    if !kanji.hanViet.isEmpty {
                                        Text(kanji.hanViet)
                                            .font(.system(size: 10, weight: .bold, design: .rounded))
                                            .tracking(0.5)
                                            .foregroundStyle(KotoTheme.hanVietAccent)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(minWidth: 54)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .liquidGlassPill(interactive: true)
                            }
                            .buttonStyle(.tactile)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .frame(height: 64)
    }

    // MARK: - Floating Liquid Glass Controls Dock

    private var controlsDock: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Text("\(strokes.count) nét")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassPill()

                Spacer(minLength: 4)

                Button {
                    if !strokes.isEmpty {
                        actionPulse += 1
                        HapticService.impact(.light)
                        strokes.removeLast()
                        scheduleRecognition()
                    }
                } label: {
                    Label("Hoàn tác", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.medium))
                }
                .adaptiveGlassButtonStyle()
                .disabled(strokes.isEmpty)

                Button {
                    actionPulse += 1
                    HapticService.impact(.light)
                    clearCanvasOnly()
                } label: {
                    Label("Xóa", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                }
                .adaptiveGlassButtonStyle()
                .disabled(strokes.isEmpty)
            }
        }
    }

    private func clearCanvasOnly() {
        recognitionTask?.cancel()
        strokes.removeAll()
        currentStroke.removeAll()
        withAnimation(reduceMotion ? nil : Motion.snappy) {
            candidates = []
        }
    }

    // MARK: - Okami-Style Tapered Ink & Genkouyoushi Guides

    private var genkouyoushiGuide: some View {
        Canvas { context, size in
            let insetRect = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 20)
            context.stroke(
                Path(insetRect),
                with: .color(KotoTheme.editorialSeparator.opacity(0.6)),
                style: StrokeStyle(lineWidth: 0.8)
            )

            let midX = size.width / 2
            let midY = size.height / 2
            var path = Path()
            path.move(to: CGPoint(x: midX, y: 12))
            path.addLine(to: CGPoint(x: midX, y: size.height - 12))
            path.move(to: CGPoint(x: 12, y: midY))
            path.addLine(to: CGPoint(x: size.width - 12, y: midY))
            context.stroke(
                path,
                with: .color(KotoTheme.editorialSeparator),
                style: StrokeStyle(lineWidth: 1, dash: [5, 5])
            )
        }
        .allowsHitTesting(false)
    }

    private func drawCalligraphyStroke(
        _ samples: [InkSample],
        in context: inout GraphicsContext,
        color: Color,
        activeTip: Bool
    ) {
        guard let first = samples.first else { return }
        if samples.count == 1 {
            let r: CGFloat = 4.2
            let dot = Path(ellipseIn: CGRect(x: first.point.x - r, y: first.point.y - r, width: r * 2, height: r * 2))
            context.fill(dot, with: .color(color))
            return
        }

        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let curr = samples[i]
            let dx = curr.point.x - prev.point.x
            let dy = curr.point.y - prev.point.y
            let dist = hypot(dx, dy)
            let dt = max(curr.timestamp - prev.timestamp, 0.004)
            let velocity = dist / CGFloat(dt)

            // Deliberate strokes render thick (9.2pt); rapid flicks taper gracefully (3.4pt)
            let baseWidth = max(3.4, min(9.2, 9.2 - velocity * 0.0042))
            let tailFactor: CGFloat = (i >= samples.count - 2) ? 0.84 : 1.0

            var seg = Path()
            seg.move(to: prev.point)
            if i + 1 < samples.count {
                let next = samples[i + 1]
                let mid = CGPoint(x: (curr.point.x + next.point.x) * 0.5, y: (curr.point.y + next.point.y) * 0.5)
                seg.addQuadCurve(to: mid, control: curr.point)
            } else {
                seg.addLine(to: curr.point)
            }

            context.stroke(
                seg,
                with: .color(color),
                style: StrokeStyle(lineWidth: baseWidth * tailFactor, lineCap: .round, lineJoin: .round)
            )
        }

        if activeTip, let tip = samples.last?.point {
            let glowR: CGFloat = 11
            let tipGlow = Path(ellipseIn: CGRect(x: tip.x - glowR, y: tip.y - glowR, width: glowR * 2, height: glowR * 2))
            context.fill(tipGlow, with: .color(color.opacity(0.24)))
        }
    }

    private func scheduleRecognition() {
        recognitionTask?.cancel()
        let rawPoints = strokes.map { $0.map(\.point) }
        guard !rawPoints.isEmpty else {
            withAnimation(reduceMotion ? nil : Motion.snappy) {
                candidates = []
            }
            return
        }

        recognitionTask = Task {
            let engine: KanjiHandwritingRecognizer?
            if let existing = recognizer {
                engine = existing
            } else {
                isEngineLoading = true
                engine = await dependencies.handwritingRecognizer()
                recognizer = engine
                isEngineLoading = false
            }
            guard let engine, !Task.isCancelled else { return }

            let latestRawPoints = strokes.map { $0.map(\.point) }
            guard !latestRawPoints.isEmpty else { return }

            let results = await Task.detached(priority: .userInitiated) {
                engine.recognize(userStrokes: latestRawPoints, limit: 12)
            }.value

            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : Motion.snappy) {
                candidates = results
            }
        }
    }
}
