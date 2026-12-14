import SwiftUI

/// Interactive stroke-by-stroke Kanji Tracing Dojo with guided start dot, arrow, hide-guide mode,
/// forgiving stroke validator, and vermilion Hanko seal slam on completion.
public struct KanjiTracingDojoView: View {
    public let entry: KanjiEntry

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var currentStrokeIndex = 0
    @State private var completedStrokes: [[CGPoint]] = []
    @State private var activeStroke: [CGPoint] = []
    @State private var hideGuideTemplate = false
    @State private var feedbackMessage: String?
    @State private var isDone = false
    @State private var stampScale: CGFloat = 1.55
    @State private var stampVisible = false
    @State private var pulseDot = false

    public init(entry: KanjiEntry) {
        self.entry = entry
    }

    private var totalStrokes: Int {
        entry.strokePaths.count
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Text(entry.literal)
                        .font(KotoTheme.minchoFont(size: 36, weight: .bold))
                        .foregroundStyle(KotoTheme.aizomeIndigo)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if !entry.hanViet.isEmpty {
                                HanVietBadge(entry.hanViet, prominent: true)
                            }
                            Text("Nét \(min(currentStrokeIndex + 1, max(1, totalStrokes)))/\(max(1, totalStrokes))")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .foregroundStyle(KotoTheme.inkSecondary)
                        }
                        Text(entry.cleanMeaningVi)
                            .font(.caption)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        HapticService.selection()
                        withAnimation(reduceMotion ? nil : Motion.glassMorph) {
                            hideGuideTemplate.toggle()
                        }
                    } label: {
                        Label(hideGuideTemplate ? "Hiện nét" : "Ẩn nét mẫu", systemImage: hideGuideTemplate ? "eye" : "eye.slash")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(hideGuideTemplate ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .liquidGlassPill(
                                tint: hideGuideTemplate ? KotoTheme.aizomeIndigo.opacity(0.20) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(.tactile)
                }

                GeometryReader { geo in
                    let side = max(210, min(geo.size.width, geo.size.height, 340))
                    ZStack {
                        KotoTheme.calligraphyPaper

                        gridCrosshairs

                        // KanjiVG faint guide + highlighted active stroke + completed strokes
                        Canvas { context, size in
                            let scale = size.width / 109.0
                            let transform = CGAffineTransform(scaleX: scale, y: scale)

                            if !hideGuideTemplate {
                                for (idx, d) in entry.strokePaths.enumerated() where idx >= currentStrokeIndex {
                                    let p = SVGPathParser.parse(d).applying(transform)
                                    let isCurrent = (idx == currentStrokeIndex)
                                    context.stroke(
                                        p,
                                        with: .color(isCurrent ? KotoTheme.aizomeIndigo.opacity(0.32) : KotoTheme.inkTertiary.opacity(0.18)),
                                        style: StrokeStyle(lineWidth: isCurrent ? 7.0 : 4.5, lineCap: .round, lineJoin: .round)
                                    )
                                }
                            }

                            for stroke in completedStrokes {
                                drawSmoothPath(stroke, in: &context, color: KotoTheme.inkPrimary, width: 8.5)
                            }
                            if !activeStroke.isEmpty {
                                drawSmoothPath(activeStroke, in: &context, color: KotoTheme.aizomeIndigo, width: 8.5)
                            }
                        }
                        .frame(width: side, height: side)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    guard !isDone, currentStrokeIndex < totalStrokes else { return }
                                    let clamped = CGPoint(
                                        x: max(0, min(side, value.location.x)),
                                        y: max(0, min(side, value.location.y))
                                    )
                                    activeStroke.append(clamped)
                                }
                                .onEnded { _ in
                                    evaluateDrawnStroke(canvasSize: side)
                                }
                        )

                        // Pulsing start dot + direction indicator for current guided stroke
                        if !isDone, currentStrokeIndex < totalStrokes {
                            let d = entry.strokePaths[currentStrokeIndex]
                            let pts = SVGPathParser.samplePoints(d, count: 8)
                            if let start = pts.first {
                                let scale = side / 109.0
                                let sx = start.x * scale
                                let sy = start.y * scale
                                Circle()
                                    .fill(KotoTheme.hanVietAccent)
                                    .frame(width: 14, height: 14)
                                    .scaleEffect(pulseDot && !reduceMotion ? 1.35 : 1.0)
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

                        // Completed Hanko Seal Slam Overlay
                        if stampVisible {
                            VStack(spacing: 6) {
                                Text("優")
                                    .font(KotoTheme.minchoFont(size: 46, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 82, height: 82)
                                    .background(KotoTheme.hanVietAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.85), lineWidth: 2.5)
                                    )
                                    .rotationEffect(.degrees(-6))
                                    .scaleEffect(stampScale)

                                Text("Hoàn hảo!")
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(KotoTheme.hanVietAccent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(KotoTheme.editorialSurface, in: Capsule())
                            }
                            .allowsHitTesting(false)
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
                .frame(maxHeight: 350)

                if let feedbackMessage {
                    Text(feedbackMessage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isDone ? KotoTheme.jlptColor(for: 5) : KotoTheme.hanVietAccent)
                        .multilineTextAlignment(.center)
                } else {
                    Text(isDone ? "Đã ghi nhận luyện viết hôm nay!" : "Tập tô theo thứ tự nét và chấm đỏ hướng dẫn.")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkSecondary)
                }

                AdaptiveGlassContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            HapticService.impact(.light)
                            resetDojo()
                        } label: {
                            Label("Viết lại", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(KotoTheme.inkPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .liquidGlassPill(interactive: true)
                        }
                        .buttonStyle(.tactile)

                        Button {
                            dismiss()
                        } label: {
                            Text(isDone ? "Xong" : "Đóng")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(KotoTheme.aizomeIndigo.opacity(0.88), in: Capsule())
                                .liquidGlassPill(tint: KotoTheme.aizomeIndigo, interactive: true)
                        }
                        .buttonStyle(.tactile)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Luyện viết • \(entry.literal)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
            .onAppear {
                if !reduceMotion {
                    withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                        pulseDot = true
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 540)
        #endif
    }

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

    private func drawSmoothPath(_ points: [CGPoint], in context: inout GraphicsContext, color: Color, width: CGFloat) {
        guard let first = points.first else { return }
        if points.count == 1 {
            let r = width * 0.5
            context.fill(Path(ellipseIn: CGRect(x: first.x - r, y: first.y - r, width: width, height: width)), with: .color(color))
            return
        }
        var p = Path()
        p.move(to: first)
        for pt in points.dropFirst() {
            p.addLine(to: pt)
        }
        context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func evaluateDrawnStroke(canvasSize: CGFloat) {
        defer { activeStroke = [] }
        guard !isDone, currentStrokeIndex < totalStrokes else { return }
        let d = entry.strokePaths[currentStrokeIndex]
        let result = KanjiStrokeValidator.validate(userStroke: activeStroke, againstKanjiVGPath: d, canvasSize: canvasSize)
        switch result {
        case .accepted:
            feedbackMessage = nil
            completedStrokes.append(activeStroke)
            currentStrokeIndex += 1
            HapticService.impact(.light)
            if currentStrokeIndex >= totalStrokes {
                isDone = true
                StudyStampStore.shared.recordStudyToday()
                feedbackMessage = "Xuất sắc! Bạn đã hoàn thành chữ \(entry.literal)."
                stampScale = reduceMotion ? 1.0 : 1.55
                stampVisible = true
                withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) {
                    stampScale = 1.0
                }
                HapticService.impact(.heavy)
            }
        case .rejected(let hintVi):
            feedbackMessage = hintVi
            HapticService.notification(.warning)
        }
    }

    private func resetDojo() {
        currentStrokeIndex = 0
        completedStrokes = []
        activeStroke = []
        feedbackMessage = nil
        isDone = false
        stampVisible = false
    }
}
