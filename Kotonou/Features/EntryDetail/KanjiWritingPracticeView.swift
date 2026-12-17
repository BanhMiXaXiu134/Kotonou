import SwiftUI

/// Interactive Kanji writing practice view supporting Guided (Theo nét mẫu) and Free (Tự viết không mẫu)
/// modes with outward-offset `StrokeNumberLayout`, quadratic Bézier calligraphy ink, directional hints,
/// and accuracy grading via `KanjiStrokeEvaluator`.
public struct KanjiWritingPracticeView: View {
    public enum PracticeMode: String, CaseIterable, Identifiable {
        case guided = "Theo nét mẫu"
        case free = "Tự viết không mẫu"
        public var id: String { rawValue }
    }

    private struct InkSample {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    public let entry: KanjiEntry

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var mode: PracticeMode = .guided
    @State private var currentStrokeIndex = 0
    @State private var completedStrokes: [[InkSample]] = []
    @State private var activeStroke: [InkSample] = []
    @State private var hideGuideInGuidedMode = false
    @State private var showFreeHintFlash = false
    @State private var strokeResults: [StrokeEvaluationResult] = []
    @State private var overallAccuracy: Double?
    @State private var feedbackMessage: String?
    @State private var isDone = false
    @State private var stampScale: CGFloat = 1.55
    @State private var stampVisible = false
    @State private var pulseDot = false
    @State private var badgeCenters: [CGPoint] = []
    @State private var lastCanvasSide: CGFloat = 280

    public init(entry: KanjiEntry) {
        self.entry = entry
    }

    private var totalStrokes: Int {
        entry.strokePaths.count
    }

    public var body: some View {
        VStack(spacing: 14) {
            topDismissBar

            kanjiHeaderCard

            modePicker

            GeometryReader { geo in
                let side = max(210, min(geo.size.width, geo.size.height, 340))
                ZStack {
                    KotoTheme.calligraphyPaper

                    gridCrosshairs

                    Canvas { context, size in
                        let scale = size.width / 109.0
                        let transform = CGAffineTransform(scaleX: scale, y: scale)

                        if mode == .guided {
                            if !hideGuideInGuidedMode {
                                for (idx, d) in entry.strokePaths.enumerated() where idx >= currentStrokeIndex {
                                    let p = SVGPathParser.parse(d).applying(transform)
                                    let isCurrent = (idx == currentStrokeIndex)
                                    context.stroke(
                                        p,
                                        with: .color(isCurrent ? KotoTheme.aizomeIndigo.opacity(0.34) : KotoTheme.inkTertiary.opacity(0.18)),
                                        style: StrokeStyle(lineWidth: isCurrent ? 7.0 : 4.5, lineCap: .round, lineJoin: .round)
                                    )
                                }
                            }
                        } else if showFreeHintFlash || isDone {
                            for d in entry.strokePaths {
                                let p = SVGPathParser.parse(d).applying(transform)
                                context.stroke(
                                    p,
                                    with: .color(isDone ? KotoTheme.jlptColor(for: 5).opacity(0.28) : KotoTheme.aizomeIndigo.opacity(0.25)),
                                    style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                                )
                            }
                        }

                        for (idx, stroke) in completedStrokes.enumerated() {
                            let strokeColor: Color
                            if isDone && idx < strokeResults.count && !strokeResults[idx].isAccepted {
                                strokeColor = KotoTheme.hanVietAccent
                            } else {
                                strokeColor = KotoTheme.inkPrimary
                            }
                            drawCalligraphyStroke(stroke, in: &context, color: strokeColor, activeTip: false)
                        }
                        if !activeStroke.isEmpty {
                            drawCalligraphyStroke(activeStroke, in: &context, color: KotoTheme.aizomeIndigo, activeTip: true)
                        }
                    }
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                guard !isDone else { return }
                                if mode == .guided && currentStrokeIndex >= totalStrokes { return }
                                let clamped = CGPoint(
                                    x: max(0, min(side, value.location.x)),
                                    y: max(0, min(side, value.location.y))
                                )
                                activeStroke.append(InkSample(
                                    point: clamped,
                                    timestamp: value.time.timeIntervalSinceReferenceDate
                                ))
                            }
                            .onEnded { _ in
                                handleStrokeEnded(canvasSize: side)
                            }
                    )
                    .onAppear {
                        updateBadgeCentersIfNeeded(for: side)
                    }
                    .onChange(of: side) { _, newSide in
                        updateBadgeCentersIfNeeded(for: newSide)
                    }

                    // Non-overlapping outward stroke numbers in Guided mode
                    if mode == .guided && !hideGuideInGuidedMode && !badgeCenters.isEmpty {
                        ForEach(Array(badgeCenters.enumerated()), id: \.offset) { idx, pt in
                            if idx >= currentStrokeIndex {
                                let isCurrent = idx == currentStrokeIndex
                                Text("\(idx + 1)")
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(isCurrent ? .white : KotoTheme.inkSecondary)
                                    .frame(width: 14, height: 14)
                                    .background(
                                        Circle()
                                            .fill(isCurrent ? KotoTheme.aizomeIndigo : KotoTheme.editorialSurface)
                                    )
                                    .overlay(
                                        Circle()
                                            .strokeBorder(isCurrent ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator, lineWidth: 0.75)
                                    )
                                    .position(pt)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    // Pulsing start dot + direction arrow for current guided stroke
                    if mode == .guided && !isDone && currentStrokeIndex < totalStrokes {
                        let d = entry.strokePaths[currentStrokeIndex]
                        let pts = SVGPathParser.samplePoints(d, count: 8)
                        if let start = pts.first {
                            let scale = side / 109.0
                            let sx = start.x * scale
                            let sy = start.y * scale
                            Circle()
                                .fill(KotoTheme.hanVietAccent)
                                .frame(width: 13, height: 13)
                                .scaleEffect(pulseDot && !reduceMotion ? 1.32 : 1.0)
                                .opacity(0.92)
                                .position(x: sx, y: sy)
                                .allowsHitTesting(false)

                            if pts.count >= 2 {
                                let p1 = pts[1]
                                let angle = atan2(p1.y - start.y, p1.x - start.x)
                                Image(systemName: "arrow.forward")
                                    .font(.system(size: 11, weight: .black))
                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                    .rotationEffect(.radians(angle))
                                    .position(x: sx + cos(angle) * 16, y: sy + sin(angle) * 16)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    // Completed Hanko Seal + Accuracy overlay
                    if stampVisible {
                        completionOverlay
                    }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 2.0)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: 336)

            feedbackBanner

            bottomControls
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KotoTheme.editorialCanvas.ignoresSafeArea())
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    pulseDot = true
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 430, minHeight: 580)
        #endif
    }

    // MARK: - Header & Mode Controls

    private var topDismissBar: some View {
        HStack {
            Button {
                HapticService.impact(.light)
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(KotoTheme.inkPrimary)
                    .frame(width: 34, height: 34)
                    .liquidGlassCircle(interactive: true)
            }
            .buttonStyle(.tactile)
            .accessibilityLabel("Đóng")

            Spacer()

            Text("Luyện viết • \(entry.literal)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(KotoTheme.inkPrimary)

            Spacer()

            // Auxiliary guide visibility / peek button
            if mode == .guided {
                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                        hideGuideInGuidedMode.toggle()
                    }
                } label: {
                    Image(systemName: hideGuideInGuidedMode ? "eye" : "eye.slash")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(hideGuideInGuidedMode ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                        .frame(width: 34, height: 34)
                        .liquidGlassCircle(
                            tint: hideGuideInGuidedMode ? KotoTheme.aizomeIndigo.opacity(0.18) : nil,
                            interactive: true
                        )
                }
                .buttonStyle(.tactile)
                .accessibilityLabel(hideGuideInGuidedMode ? "Hiện nét mẫu" : "Ẩn nét mẫu")
            } else {
                Button {
                    HapticService.selection()
                    withAnimation(reduceMotion ? nil : Motion.snappy) {
                        showFreeHintFlash.toggle()
                    }
                } label: {
                    Image(systemName: showFreeHintFlash ? "lightbulb.fill" : "lightbulb")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(showFreeHintFlash ? KotoTheme.aizomeIndigo : KotoTheme.inkSecondary)
                        .frame(width: 34, height: 34)
                        .liquidGlassCircle(
                            tint: showFreeHintFlash ? KotoTheme.aizomeIndigo.opacity(0.18) : nil,
                            interactive: true
                        )
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Gợi ý nét")
            }
        }
    }

    private var kanjiHeaderCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(entry.literal)
                .font(KotoTheme.minchoFont(size: 40, weight: .bold))
                .foregroundStyle(KotoTheme.aizomeIndigo)
                .frame(width: 52, height: 52)
                .background(KotoTheme.aizomeSoftSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if !entry.hanViet.isEmpty {
                        HanVietBadge(entry.hanViet, prominent: true)
                    }
                    let countShown = mode == .guided ? currentStrokeIndex : completedStrokes.count
                    Text("Nét \(min(countShown, max(1, totalStrokes)))/\(max(1, totalStrokes))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                // Full wrapped Vietnamese meaning (never clipped to 1 line)
                Text(entry.cleanMeaningVi.isEmpty ? "Chữ Hán \(entry.literal)" : entry.cleanMeaningVi)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KotoTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .nintendoCard(cornerRadius: 16)
    }

    private var modePicker: some View {
        Picker("Chế độ luyện viết", selection: $mode) {
            ForEach(PracticeMode.allCases) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: mode) { _, _ in
            HapticService.selection()
            resetPractice()
        }
    }

    // MARK: - Completion & Feedback

    private var completionOverlay: some View {
        let pct = Int(((overallAccuracy ?? 0.9) * 100).rounded())
        return VStack(spacing: 8) {
            Text(pct >= 80 ? "優" : "良")
                .font(KotoTheme.minchoFont(size: 42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 74, height: 74)
                .background(
                    pct >= 70 ? KotoTheme.hanVietAccent : KotoTheme.aizomeIndigo,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 2.5)
                )
                .rotationEffect(.degrees(-6))
                .scaleEffect(stampScale)

            Text("Độ chính xác \(pct)%")
                .font(.caption.weight(.heavy).monospacedDigit())
                .foregroundStyle(KotoTheme.inkPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(KotoTheme.editorialSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1))
        }
        .allowsHitTesting(false)
    }

    private var feedbackBanner: some View {
        Group {
            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isDone ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(
                    mode == .guided
                        ? "Tập tô từng nét từ chấm đỏ theo thứ tự chuẩn."
                        : "Tự nhớ và viết đủ \(totalStrokes) nét của chữ \(entry.literal)."
                )
                .font(.caption)
                .foregroundStyle(KotoTheme.inkSecondary)
                .multilineTextAlignment(.center)
            }
        }
        .frame(minHeight: 34)
    }

    private var bottomControls: some View {
        AdaptiveGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    HapticService.impact(.light)
                    resetPractice()
                } label: {
                    Label("Viết lại", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .liquidGlassPill(interactive: true)
                }
                .buttonStyle(.tactile)

                if mode == .free && !isDone && !completedStrokes.isEmpty {
                    Button {
                        HapticService.selection()
                        gradeFreePractice(canvasSize: lastCanvasSide)
                    } label: {
                        Label("Chấm điểm", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(KotoTheme.aizomeIndigo, in: Capsule())
                    }
                    .buttonStyle(.tactile)
                } else {
                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                            mode = (mode == .guided) ? .free : .guided
                        }
                    } label: {
                        Label(
                            mode == .guided ? "Tự viết không mẫu" : "Theo nét mẫu",
                            systemImage: mode == .guided ? "pencil.and.outline" : "list.number"
                        )
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(KotoTheme.aizomeIndigo, in: Capsule())
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
    }

    // MARK: - Grid & Quadratic Calligraphy Ink

    private var gridCrosshairs: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: size.width * 0.5, y: 0))
            path.addLine(to: CGPoint(x: size.width * 0.5, y: size.height))
            path.move(to: CGPoint(x: 0, y: size.height * 0.5))
            path.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
            context.stroke(path, with: .color(KotoTheme.editorialSeparator.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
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
            let dot = Path(ellipseIn: CGRect(x: first.point.x - 4.2, y: first.point.y - 4.2, width: 8.4, height: 8.4))
            context.fill(dot, with: .color(color))
            return
        }

        let minW: CGFloat = 4.2
        let maxW: CGFloat = 9.0

        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let curr = samples[i]
            let dt = max(0.002, curr.timestamp - prev.timestamp)
            let dist = hypot(curr.point.x - prev.point.x, curr.point.y - prev.point.y)
            let velocity = dist / CGFloat(dt)
            let speedFactor = min(1.0, velocity / 1500.0)
            let width = max(minW, maxW - speedFactor * (maxW - minW))
            let tailFactor: CGFloat = (i >= samples.count - 2) ? 0.85 : 1.0

            var seg = Path()
            if i >= 2 {
                let p0 = samples[i - 2].point
                let m1 = CGPoint(x: (p0.x + prev.point.x) * 0.5, y: (p0.y + prev.point.y) * 0.5)
                let m2 = CGPoint(x: (prev.point.x + curr.point.x) * 0.5, y: (prev.point.y + curr.point.y) * 0.5)
                seg.move(to: m1)
                seg.addQuadCurve(to: m2, control: prev.point)
            } else {
                seg.move(to: prev.point)
                seg.addLine(to: curr.point)
            }

            context.stroke(seg, with: .color(color), style: StrokeStyle(lineWidth: width * tailFactor, lineCap: .round, lineJoin: .round))
        }

        if activeTip, let tip = samples.last?.point {
            let dot = Path(ellipseIn: CGRect(x: tip.x - 4.5, y: tip.y - 4.5, width: 9, height: 9))
            context.fill(dot, with: .color(color.opacity(0.32)))
        }
    }

    // MARK: - Stroke Evaluation & State

    private func updateBadgeCentersIfNeeded(for side: CGFloat) {
        lastCanvasSide = side
        guard !entry.strokePaths.isEmpty else {
            badgeCenters = []
            return
        }
        badgeCenters = StrokeNumberLayout.badgeCenters(for: entry.strokePaths, in: side)
    }

    private func handleStrokeEnded(canvasSize: CGFloat) {
        defer { activeStroke = [] }
        guard !isDone, !activeStroke.isEmpty else { return }
        lastCanvasSide = canvasSize

        if mode == .guided {
            guard currentStrokeIndex < totalStrokes else { return }
            let points = activeStroke.map(\.point)
            let result = KanjiStrokeEvaluator.evaluate(
                userStroke: points,
                againstKanjiVGPath: entry.strokePaths[currentStrokeIndex],
                canvasSize: canvasSize
            )
            if result.isAccepted {
                feedbackMessage = nil
                completedStrokes.append(activeStroke)
                strokeResults.append(result)
                currentStrokeIndex += 1
                HapticService.impact(.light)
                if currentStrokeIndex >= totalStrokes {
                    let avg = strokeResults.reduce(0.0) { $0 + $1.score } / Double(max(1, strokeResults.count))
                    finishPractice(score: avg)
                }
            } else {
                feedbackMessage = result.hintVi ?? "Nét chưa khớp — hãy viết theo nét hướng dẫn."
                HapticService.notification(.warning)
            }
        } else {
            completedStrokes.append(activeStroke)
            HapticService.impact(.light)
            if totalStrokes > 0 && completedStrokes.count >= totalStrokes {
                gradeFreePractice(canvasSize: canvasSize)
            }
        }
    }

    private func gradeFreePractice(canvasSize: CGFloat) {
        let rawStrokes = completedStrokes.map { $0.map(\.point) }
        let evaluation = KanjiStrokeEvaluator.evaluateFreePractice(
            userStrokes: rawStrokes,
            againstKanjiVGPaths: entry.strokePaths,
            canvasSize: canvasSize
        )
        strokeResults = evaluation.strokeResults
        finishPractice(score: evaluation.overallScore)
    }

    private func finishPractice(score: Double) {
        overallAccuracy = score
        isDone = true
        StudyStampStore.shared.recordStudyToday()
        let pct = Int((score * 100).rounded())
        feedbackMessage = pct >= 75
            ? "Xuất sắc (\(pct)%)! Đã ghi nhận luyện viết chữ \(entry.literal)."
            : "Hoàn thành (\(pct)%). Bạn có thể bấm Viết lại để nét chuẩn hơn."
        stampScale = reduceMotion ? 1.0 : 1.55
        stampVisible = true
        if !reduceMotion {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.56)) {
                stampScale = 1.0
            }
        }
        HapticService.impact(.heavy)
    }

    private func resetPractice() {
        currentStrokeIndex = 0
        completedStrokes = []
        activeStroke = []
        strokeResults = []
        overallAccuracy = nil
        feedbackMessage = nil
        isDone = false
        stampVisible = false
        showFreeHintFlash = false
    }
}

public typealias KanjiTracingDojoView = KanjiWritingPracticeView
