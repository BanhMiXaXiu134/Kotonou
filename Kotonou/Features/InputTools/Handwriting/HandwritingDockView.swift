import SwiftUI

/// Inline Wide Multi-Character Kana + Kanji Handwriting Keyboard Dock inside Search.
/// Supports drawing single Kanji/Kana OR continuous side-by-side words (`あい`, `日本`)
/// while live search results update directly above the dock.
public struct HandwritingDockView: View {
    @Binding public var query: String
    public let onSwitchToKeyboard: () -> Void
    public let onFinishSearch: () -> Void
    public var onOpenRadicalPicker: (() -> Void)?

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct InkSample {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    @State private var strokes: [[InkSample]] = []
    @State private var currentStroke: [InkSample] = []
    @State private var candidates: [HandwritingSequenceCandidate] = []
    @State private var strictStrokeCount: Bool = false
    @State private var isEngineLoading = true
    @State private var recognitionTask: Task<Void, Never>?
    @State private var latestRequestID: UInt64 = 0
    @State private var padClearPulse = false

    public init(
        query: Binding<String>,
        onSwitchToKeyboard: @escaping () -> Void,
        onFinishSearch: @escaping () -> Void,
        onOpenRadicalPicker: (() -> Void)? = nil
    ) {
        self._query = query
        self.onSwitchToKeyboard = onSwitchToKeyboard
        self.onFinishSearch = onFinishSearch
        self.onOpenRadicalPicker = onOpenRadicalPicker
    }

    public var body: some View {
        VStack(spacing: 8) {
            candidateRibbon

            wideCalligraphyPad

            bottomKeycapBar
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        #if os(iOS)
        .padding(.bottom, 12)
        #else
        .padding(.bottom, 8)
        #endif
        .liquidGlassCard(cornerRadius: 20, interactive: false)
        .padding(.horizontal, 8)
        #if os(iOS)
        .padding(.bottom, 4)
        #else
        .padding(.bottom, 6)
        #endif
        .task {
            isEngineLoading = true
            _ = await dependencies.handwritingEngine.warmUp(database: dependencies.database)
            isEngineLoading = false
            if !strokes.isEmpty {
                scheduleRecognition(debounced: false)
            }
        }
    }

    // MARK: - Top Candidate Ribbon (Fixed 46pt Height — Zero Jump)

    private static let quickSamples = ["あい", "日本", "食べる"]

    private var candidateRibbon: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if candidates.isEmpty {
                        if strokes.isEmpty {
                            HStack(spacing: 7) {
                                Text("Thử:")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkTertiary)

                                ForEach(Self.quickSamples, id: \.self) { sample in
                                    Button {
                                        HapticService.selection()
                                        query = sample
                                    } label: {
                                        Text(sample)
                                            .font(KotoTheme.minchoFont(size: 15, weight: .bold))
                                            .foregroundStyle(KotoTheme.aizomeIndigo)
                                            .padding(.horizontal, 10)
                                            .frame(height: 30)
                                            .liquidGlassPill(tint: KotoTheme.aizomeIndigo.opacity(0.14), interactive: true)
                                    }
                                    .buttonStyle(.tactile)
                                }

                                Text("hoặc vẽ bên dưới")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkTertiary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 4)
                            .frame(height: 42)
                        } else {
                            HStack(spacing: 6) {
                                if isEngineLoading {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(isEngineLoading ? "Đang nạp bộ nhận diện..." : "Chưa có gợi ý phù hợp")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 42)
                        }
                    } else {
                        ForEach(Array(candidates.prefix(12).enumerated()), id: \.element.id) { idx, cand in
                            let isTop = idx == 0
                            Button {
                                HapticService.impact(.light)
                                query.append(cand.text)
                                clearPadWithFeedback()
                            } label: {
                                VStack(spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(cand.text)
                                            .font(KotoTheme.minchoFont(size: cand.isMultiChar ? 20 : 24, weight: .bold))
                                            .foregroundStyle(isTop ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                                            .lineLimit(1)

                                        if cand.isMultiChar && cand.isDictionaryWord {
                                            Image(systemName: "sparkle")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                        }
                                    }

                                    if !cand.isMultiChar && !cand.hanViet.isEmpty {
                                        Text(cand.hanViet)
                                            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                                            .foregroundStyle(KotoTheme.hanVietAccent)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, cand.isMultiChar ? 14 : 10)
                                .frame(minWidth: 52, minHeight: 48, maxHeight: 48)
                                .liquidGlassCard(
                                    cornerRadius: 12,
                                    tint: isTop ? KotoTheme.aizomeIndigo.opacity(0.22) : nil,
                                    interactive: true
                                )
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                }
                .padding(.horizontal, 2)
                .padding(.trailing, 20)
            }
        }
        .mask {
            GeometryReader { geo in
                let trailingFade = min(0.18, 24.0 / max(geo.size.width, 1.0))
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: max(0.0, 1.0 - trailingFade)),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .frame(height: 52)
    }

    // MARK: - Wide Continuous Calligraphy Pad

    private var wideCalligraphyPad: some View {
        GeometryReader { geo in
            let w = max(240, geo.size.width)
            let h = max(180, geo.size.height)

            ZStack(alignment: .top) {
                KotoTheme.calligraphyPaper

                // Two side-by-side Genkouyoushi dotted squares with center crosshairs
                Canvas { context, size in
                    let gridColor = KotoTheme.editorialSeparator.opacity(0.6)
                    let cellPadding: CGFloat = 10
                    let gap: CGFloat = 10
                    let boxSize = min((size.width - cellPadding * 2 - gap) * 0.5, size.height - cellPadding * 2)
                    let totalBoxesWidth = boxSize * 2 + gap
                    let startX = (size.width - totalBoxesWidth) * 0.5
                    let startY = (size.height - boxSize) * 0.5

                    var outerDotted = Path()
                    var crosshairDotted = Path()
                    for slot in 0..<2 {
                        let x0 = startX + CGFloat(slot) * (boxSize + gap)
                        let rect = CGRect(x: x0, y: startY, width: boxSize, height: boxSize)
                        outerDotted.addRoundedRect(in: rect, cornerSize: CGSize(width: 8, height: 8))

                        crosshairDotted.move(to: CGPoint(x: rect.minX, y: rect.midY))
                        crosshairDotted.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                        crosshairDotted.move(to: CGPoint(x: rect.midX, y: rect.minY))
                        crosshairDotted.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                    }
                    context.stroke(
                        outerDotted,
                        with: .color(gridColor),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                    context.stroke(
                        crosshairDotted,
                        with: .color(gridColor.opacity(0.65)),
                        style: StrokeStyle(lineWidth: 0.9, dash: [3, 4])
                    )
                }
                .allowsHitTesting(false)

                Canvas { context, _ in
                    for stroke in strokes {
                        drawInkStroke(stroke, in: &context, color: KotoTheme.inkPrimary, activeTip: false)
                    }
                    if !currentStroke.isEmpty {
                        drawInkStroke(currentStroke, in: &context, color: KotoTheme.aizomeIndigo, activeTip: true)
                    }
                }
                .opacity(padClearPulse ? 0.35 : 1.0)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            if currentStroke.isEmpty {
                                recognitionTask?.cancel()
                                currentStroke.reserveCapacity(64)
                            }
                            let clamped = CGPoint(
                                x: max(0, min(w, value.location.x)),
                                y: max(0, min(h, value.location.y))
                            )
                            if let last = currentStroke.last {
                                let dx = clamped.x - last.point.x
                                let dy = clamped.y - last.point.y
                                if dx * dx + dy * dy < 2.25 { return }
                            }
                            currentStroke.append(
                                InkSample(point: clamped, timestamp: value.time.timeIntervalSinceReferenceDate)
                            )
                        }
                        .onEnded { _ in
                            if !currentStroke.isEmpty {
                                strokes.append(currentStroke)
                                currentStroke = []
                                scheduleRecognition(debounced: true)
                            }
                        }
                )

                if strokes.isEmpty && currentStroke.isEmpty {
                    VStack(spacing: 4) {
                        Image(systemName: "scribble.variable")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(KotoTheme.inkTertiary)
                        Text("Viết 1 chữ hoặc viết liền nhiều chữ cạnh nhau")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(KotoTheme.inkTertiary)
                    }
                    .frame(width: w, height: h)
                    .allowsHitTesting(false)
                }

                // Subtle top-left stroke count & top-right strict count toggle
                HStack {
                    Text("\(strokes.count) nét")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(KotoTheme.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(KotoTheme.editorialSurface.opacity(0.78), in: Capsule())

                    Spacer()

                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                            strictStrokeCount.toggle()
                        }
                        if !strokes.isEmpty {
                            scheduleRecognition(debounced: false)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: strictStrokeCount ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Đúng nét")
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(strictStrokeCount ? .white : KotoTheme.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            strictStrokeCount ? KotoTheme.hanVietAccent : KotoTheme.editorialSurface.opacity(0.78),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
            )
        }
        .frame(height: 200)
    }

    // MARK: - Bottom Keycap Bar

    private var bottomKeycapBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        HapticService.selection()
                        recognitionTask?.cancel()
                        if !strokes.isEmpty {
                            strokes.removeLast()
                            if strokes.isEmpty {
                                candidates = []
                            } else {
                                scheduleRecognition(debounced: false)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(strokes.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary)
                            .frame(width: 38, height: 36)
                            .liquidGlassCard(cornerRadius: 10, interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .disabled(strokes.isEmpty)
                    .accessibilityLabel("Hoàn tác")

                    Button {
                        HapticService.impact(.light)
                        clearPadWithFeedback()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(strokes.isEmpty ? KotoTheme.inkTertiary : KotoTheme.hanVietAccent)
                            .frame(width: 38, height: 36)
                            .liquidGlassCard(cornerRadius: 10, interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .disabled(strokes.isEmpty && currentStroke.isEmpty)
                    .accessibilityLabel("Xoá bảng vẽ")

                    Button {
                        HapticService.selection()
                        if !query.isEmpty {
                            query.removeLast()
                        }
                    } label: {
                        Image(systemName: "delete.left")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(query.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary)
                            .frame(width: 38, height: 36)
                            .liquidGlassCard(cornerRadius: 10, interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .disabled(query.isEmpty)
                    .accessibilityLabel("Xoá ký tự cuối")

                    if let onOpenRadicalPicker {
                        Button {
                            HapticService.selection()
                            onOpenRadicalPicker()
                        } label: {
                            Image(systemName: "square.grid.3x3")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(KotoTheme.aizomeIndigo)
                                .frame(width: 38, height: 36)
                                .liquidGlassCard(cornerRadius: 10, interactive: true)
                        }
                        .buttonStyle(.tactile)
                        .accessibilityLabel("Bộ thủ")
                    }

                    Button {
                        HapticService.selection()
                        onSwitchToKeyboard()
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(KotoTheme.inkPrimary)
                            .frame(width: 38, height: 36)
                            .liquidGlassCard(cornerRadius: 10, interactive: true)
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("Bàn phím")
                }

                Spacer(minLength: 8)

                Button {
                    HapticService.impact(.light)
                    if let top = candidates.first?.text, query.isEmpty {
                        query = top
                    }
                    onFinishSearch()
                } label: {
                    Text("Tìm")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(KotoTheme.aizomeIndigo.opacity(0.88), in: Capsule())
                        .liquidGlassPill(tint: KotoTheme.aizomeIndigo, interactive: true)
                }
                .buttonStyle(.tactile)
            }
        }
        .frame(height: 44)
    }

    // MARK: - Ink Rendering & Recognition

    private func drawInkStroke(_ samples: [InkSample], in context: inout GraphicsContext, color: Color, activeTip: Bool) {
        guard let first = samples.first else { return }
        if samples.count == 1 {
            let dot = Path(ellipseIn: CGRect(x: first.point.x - 3.6, y: first.point.y - 3.6, width: 7.2, height: 7.2))
            context.fill(dot, with: .color(color))
            return
        }

        let minWidth: CGFloat = 3.2
        let maxWidth: CGFloat = 7.5

        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let curr = samples[i]
            let dt = max(0.001, curr.timestamp - prev.timestamp)
            let dist = hypot(curr.point.x - prev.point.x, curr.point.y - prev.point.y)
            let velocity = dist / CGFloat(dt)
            let normalizedSpeed = min(1.0, velocity / 1400.0)
            let width = max(minWidth, maxWidth - normalizedSpeed * (maxWidth - minWidth))

            var seg = Path()
            if i >= 2 {
                let p0 = samples[i - 2].point
                let mid1 = CGPoint(x: (p0.x + prev.point.x) * 0.5, y: (p0.y + prev.point.y) * 0.5)
                let mid2 = CGPoint(x: (prev.point.x + curr.point.x) * 0.5, y: (prev.point.y + curr.point.y) * 0.5)
                seg.move(to: mid1)
                seg.addQuadCurve(to: mid2, control: prev.point)
            } else {
                seg.move(to: prev.point)
                seg.addLine(to: curr.point)
            }

            context.stroke(seg, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        if activeTip, let tip = samples.last?.point {
            let dot = Path(ellipseIn: CGRect(x: tip.x - 3.8, y: tip.y - 3.8, width: 7.6, height: 7.6))
            context.fill(dot, with: .color(color.opacity(0.85)))
        }
    }

    private func clearPadWithFeedback() {
        recognitionTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            padClearPulse = true
        }
        strokes = []
        currentStroke = []
        candidates = []
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                padClearPulse = false
            }
        }
    }

    private func scheduleRecognition(debounced: Bool) {
        recognitionTask?.cancel()
        let snapshot = strokes.map { $0.map(\.point) }
        guard !snapshot.isEmpty else {
            latestRequestID &+= 1
            candidates = []
            return
        }

        latestRequestID &+= 1
        let requestID = latestRequestID
        let strict = strictStrokeCount
        let db = dependencies.database
        let engine = dependencies.handwritingEngine

        recognitionTask = Task {
            if debounced {
                try? await Task.sleep(for: .milliseconds(65))
                guard !Task.isCancelled else { return }
            }
            if isEngineLoading {
                _ = await engine.warmUp(database: db)
                await MainActor.run { isEngineLoading = false }
            }
            guard !Task.isCancelled else { return }

            guard let response = await engine.recognizeSequence(
                strokes: snapshot,
                database: db,
                limit: 12,
                strictStrokeCount: strict,
                requestID: requestID
            ) else {
                return
            }

            guard !Task.isCancelled, response.requestID == latestRequestID else { return }
            candidates = response.candidates
        }
    }
}
