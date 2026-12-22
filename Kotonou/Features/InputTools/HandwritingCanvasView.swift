import SwiftUI

/// Spacious iOS-first calligraphy pad for effortless complex Kanji (10–18 strokes) and multi-character lookup.
/// - Maximizes the square `田`-grid canvas to full width minus minimal horizontal margins (`14pt`, >= `330pt × 330pt` on standard iPhones).
/// - Uses pre-baked completed stroke `Path` buckets for zero-lag 120Hz ink rendering and `65ms` post-pen-up debounce.
/// - Consolidates Undo, Clear, Backspace, Bộ thủ, and Search into one compact Liquid Glass bottom control bar.
public struct HandwritingCanvasView: View {
    public let onSelectKanji: (String) -> Void

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct InkSample {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    private struct BakedStroke {
        let samples: [InkSample]
        let finePath: Path    // ~4.0pt (rapid flicks)
        let mediumPath: Path  // ~6.0pt (normal strokes)
        let thickPath: Path   // ~8.2pt (slow / corners)
        let startDot: Path?
    }

    @AppStorage(KotoSettingsKeys.handwritingBackendPreference) private var handwritingBackendRaw: String = HandwritingBackendPreference.auto.rawValue
    @State private var composedText: String = ""
    @State private var strokes: [BakedStroke] = []
    @State private var currentStroke: [InkSample] = []
    @State private var candidates: [HandwritingSequenceCandidate] = []
    @State private var strictStrokeCount: Bool = false
    @State private var isEngineLoading = true
    @State private var recognitionTask: Task<Void, Never>?
    @State private var latestRequestID: UInt64 = 0
    @State private var canvasWipeScale: CGFloat = 1.0
    @State private var canvasWipeOpacity: Double = 1.0
    @State private var isShowingRadicalPicker = false
    @State private var radicals: [(char: String, count: Int)] = []
    @State private var selectedRadical: String?
    @State private var radicalKanji: [KanjiEntry] = []

    public init(onSelectKanji: @escaping (String) -> Void) {
        self.onSelectKanji = onSelectKanji
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                composerHeader

                candidateStripAboveCanvas

                GeometryReader { geo in
                    let side = max(220, min(geo.size.width, geo.size.height, 520))
                    ZStack(alignment: .topLeading) {
                        KotoTheme.calligraphyPaper

                        genkouyoushiGuide

                        Canvas { context, _ in
                            let inkColor = KotoTheme.inkPrimary
                            for stroke in strokes {
                                if let dot = stroke.startDot {
                                    context.fill(dot, with: .color(inkColor))
                                } else {
                                    if !stroke.thickPath.isEmpty {
                                        context.stroke(
                                            stroke.thickPath,
                                            with: .color(inkColor),
                                            style: StrokeStyle(lineWidth: 8.2, lineCap: .round, lineJoin: .round)
                                        )
                                    }
                                    if !stroke.mediumPath.isEmpty {
                                        context.stroke(
                                            stroke.mediumPath,
                                            with: .color(inkColor),
                                            style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round)
                                        )
                                    }
                                    if !stroke.finePath.isEmpty {
                                        context.stroke(
                                            stroke.finePath,
                                            with: .color(inkColor),
                                            style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                                        )
                                    }
                                }
                            }
                            if !currentStroke.isEmpty {
                                drawActiveStroke(currentStroke, in: &context, color: KotoTheme.aizomeIndigo)
                            }
                        }
                        .frame(width: side, height: side)
                        .scaleEffect(canvasWipeScale)
                        .opacity(canvasWipeOpacity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    if currentStroke.isEmpty {
                                        recognitionTask?.cancel()
                                        currentStroke.reserveCapacity(64)
                                    }
                                    let clamped = CGPoint(
                                        x: max(0, min(side, value.location.x)),
                                        y: max(0, min(side, value.location.y))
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
                                        strokes.append(Self.bakeStroke(currentStroke))
                                        currentStroke.removeAll(keepingCapacity: true)
                                        scheduleRecognition(debounced: true)
                                    }
                                }
                        )

                        if strokes.isEmpty && currentStroke.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "pencil.and.scribble")
                                    .font(.title.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkTertiary)
                                Text(composedText.isEmpty ? "Vẽ chữ Hán vào ô 田" : "Viết tiếp chữ tiếp theo")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                            .frame(width: side, height: side)
                            .allowsHitTesting(false)
                        }

                        // Compact top-left live stroke count + strict count toggle
                        HStack(spacing: 6) {
                            Text("\(strokes.count) nét")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(interactive: false)

                            Button {
                                HapticService.selection()
                                withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                                    strictStrokeCount.toggle()
                                }
                                if !strokes.isEmpty {
                                    scheduleRecognition(debounced: false)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: strictStrokeCount ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("Đúng số nét")
                                        .font(.caption2.weight(.bold))
                                }
                                .foregroundStyle(strictStrokeCount ? Color.white : KotoTheme.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(
                                    tint: strictStrokeCount ? KotoTheme.hanVietAccent : nil,
                                    interactive: true
                                )
                            }
                            .buttonStyle(.tactile)
                        }
                        .padding(10)
                    }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 2.0)
                    )
                    .background(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(KotoTheme.cardBottomLip)
                            .offset(y: 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                bottomLiquidGlassBar
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Viết tay Hán tự")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    .accessibilityLabel("Đóng")
                }
                #if os(iOS)
                ToolbarItem(placement: .primaryAction) {
                    let currentPref = HandwritingBackendPreference(rawValue: handwritingBackendRaw) ?? .auto
                    Menu {
                        ForEach(HandwritingBackendPreference.allCases) { pref in
                            Button {
                                HapticService.selection()
                                handwritingBackendRaw = pref.rawValue
                                if !strokes.isEmpty {
                                    scheduleRecognition(debounced: false)
                                }
                            } label: {
                                Label(
                                    pref.title,
                                    systemImage: currentPref == pref ? "checkmark" : "pencil.tip"
                                )
                            }
                        }
                    } label: {
                        Text(currentPref.shortLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                    .accessibilityLabel("Chọn bộ nhận diện viết tay")
                }
                #endif
            }
            .sheet(isPresented: $isShowingRadicalPicker) {
                radicalQuickPickerSheet
            }
            .task {
                isEngineLoading = true
                _ = await dependencies.handwritingEngine.warmUp(database: dependencies.database)
                isEngineLoading = false
                if !strokes.isEmpty {
                    scheduleRecognition(debounced: false)
                }
            }
            .onDisappear {
                recognitionTask?.cancel()
                recognitionTask = nil
            }
        }
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modifier(PagePresentationSizingModifier())
        #else
        .frame(minWidth: 460, minHeight: 620)
        #endif
        .interactiveDismissDisabled(true)
    }

    // MARK: - 1. Compact Composer Header

    private var composerHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if composedText.isEmpty {
                    Text("Chạm chữ gợi ý để ghép từ (vd: 委員会)")
                        .font(.caption)
                        .foregroundStyle(KotoTheme.inkTertiary)
                        .lineLimit(1)
                } else {
                    Text(composedText)
                        .font(KotoTheme.minchoFont(size: 26, weight: .bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
            )
        }
    }

    // MARK: - 2. Generous Candidate Strip Directly Above Canvas (>= 52pt x 52pt tiles)

    private var candidateStripAboveCanvas: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if candidates.isEmpty {
                    HStack(spacing: 8) {
                        if isEngineLoading && !strokes.isEmpty {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(
                            strokes.isEmpty
                                ? "Gợi ý Hán tự & nghĩa ngắn sẽ hiện ở đây"
                                : (isEngineLoading ? "Đang nạp bộ nhận diện nét..." : "Chưa tìm thấy Hán tự phù hợp")
                        )
                        .font(.subheadline)
                        .foregroundStyle(KotoTheme.inkSecondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 68)
                } else {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, cand in
                        let isTopMatch = (idx == 0)
                        let shortGloss = cand.entry.map { shortVietnameseGloss(for: $0) } ?? (cand.isDictionaryWord ? "Từ vựng" : "")
                        Button {
                            HapticService.impact(.light)
                            composedText.append(cand.text)
                            wipeAndClearCanvas()
                        } label: {
                            VStack(spacing: 1) {
                                Text(cand.text)
                                    .font(KotoTheme.minchoFont(size: cand.isMultiChar ? 22 : 28, weight: .bold))
                                    .foregroundStyle(isTopMatch ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)

                                if !cand.hanViet.isEmpty {
                                    Text(cand.hanViet)
                                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                                        .tracking(0.3)
                                        .foregroundStyle(KotoTheme.hanVietAccent)
                                        .lineLimit(1)
                                } else if !shortGloss.isEmpty {
                                    Text(shortGloss)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(minWidth: 56, maxWidth: cand.isMultiChar ? 128 : 80, minHeight: 56)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        isTopMatch ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator,
                                        lineWidth: isTopMatch ? 2.0 : 1.5
                                    )
                            )
                            .background(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(isTopMatch ? KotoTheme.aizomeIndigo.opacity(0.35) : KotoTheme.cardBottomLip)
                                    .offset(y: 2)
                            }
                            .padding(.bottom, 2)
                        }
                        .buttonStyle(.tactile)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 70)
    }

    private func shortVietnameseGloss(for kanji: KanjiEntry) -> String {
        let stripped = VocabEntry.stripEnglishMarker(kanji.meaningVi)
        let firstPart = stripped.split(separator: ";").first.map(String.init) ?? stripped
        let subPart = firstPart.split(separator: ",").first.map(String.init) ?? firstPart
        let words = subPart.split(whereSeparator: \.isWhitespace).prefix(2)
        return words.joined(separator: " ")
    }

    // MARK: - 3. Consolidated Compact Bottom Liquid Glass Control Bar

    private var bottomLiquidGlassBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                barIconButton(
                    systemImage: "arrow.uturn.backward",
                    label: "Hoàn tác",
                    foreground: strokes.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary,
                    disabled: strokes.isEmpty
                ) {
                    if !strokes.isEmpty {
                        HapticService.impact(.light)
                        strokes.removeLast()
                        scheduleRecognition(debounced: false)
                    }
                }

                barIconButton(
                    systemImage: "trash",
                    label: "Xoá bảng vẽ",
                    foreground: strokes.isEmpty ? KotoTheme.inkTertiary : KotoTheme.hanVietAccent,
                    disabled: strokes.isEmpty && currentStroke.isEmpty
                ) {
                    HapticService.impact(.light)
                    wipeAndClearCanvas()
                }

                barIconButton(
                    systemImage: "delete.left",
                    label: "Xoá một ký tự",
                    foreground: composedText.isEmpty ? KotoTheme.inkTertiary : KotoTheme.inkPrimary,
                    disabled: composedText.isEmpty
                ) {
                    HapticService.impact(.light)
                    if !composedText.isEmpty {
                        composedText.removeLast()
                    }
                }

                Button {
                    HapticService.selection()
                    isShowingRadicalPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.3x3")
                            .font(.system(size: 13, weight: .bold))
                        Text("Bộ thủ")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(KotoTheme.aizomeIndigo)
                    .padding(.horizontal, 10)
                    .frame(height: 42)
                    .liquidGlassCard(cornerRadius: 12, interactive: true)
                }
                .buttonStyle(.tactile)
                .accessibilityLabel("Tra theo Bộ thủ")

                Spacer(minLength: 4)

                Button {
                    let target = !composedText.isEmpty ? composedText : (candidates.first?.text ?? "")
                    guard !target.isEmpty else { return }
                    HapticService.impact(.medium)
                    onSelectKanji(target)
                    dismiss()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline.weight(.bold))
                        Text("Tra ngay")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .liquidGlassPill(
                        tint: (composedText.isEmpty && candidates.isEmpty)
                            ? KotoTheme.inkTertiary.opacity(0.45)
                            : KotoTheme.aizomeIndigo,
                        interactive: true
                    )
                }
                .buttonStyle(.tactile)
                .disabled(composedText.isEmpty && candidates.isEmpty)
            }
            .padding(6)
            .liquidGlassBar(cornerRadius: 18)
        }
    }

    private func barIconButton(
        systemImage: String,
        label: String,
        foreground: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(foreground)
                .frame(width: 42, height: 42)
                .liquidGlassCard(cornerRadius: 12, interactive: true)
        }
        .buttonStyle(.tactile)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func wipeAndClearCanvas() {
        recognitionTask?.cancel()
        if !reduceMotion && !strokes.isEmpty {
            withAnimation(.easeIn(duration: 0.10)) {
                canvasWipeScale = 0.95
                canvasWipeOpacity = 0.0
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(105))
                strokes.removeAll()
                currentStroke.removeAll()
                candidates = []
                canvasWipeScale = 1.0
                canvasWipeOpacity = 1.0
            }
        } else {
            strokes.removeAll()
            currentStroke.removeAll()
            candidates = []
        }
    }

    // MARK: - Crisp 田-Grid Guides & Pre-Baked Sumi Ink

    private var genkouyoushiGuide: some View {
        Canvas { context, size in
            let pad: CGFloat = 10
            let insetRect = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
            context.stroke(
                Path(insetRect),
                with: .color(KotoTheme.inkTertiary.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1.1)
            )

            // Subtle diagonal ghost guides
            var diagonals = Path()
            diagonals.move(to: CGPoint(x: insetRect.minX, y: insetRect.minY))
            diagonals.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY))
            diagonals.move(to: CGPoint(x: insetRect.maxX, y: insetRect.minY))
            diagonals.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.maxY))
            context.stroke(
                diagonals,
                with: .color(KotoTheme.inkTertiary.opacity(0.14)),
                style: StrokeStyle(lineWidth: 0.85, dash: [4, 6])
            )

            // Crisp 田 center crosshairs
            let midX = size.width * 0.5
            let midY = size.height * 0.5
            var cross = Path()
            cross.move(to: CGPoint(x: midX, y: insetRect.minY))
            cross.addLine(to: CGPoint(x: midX, y: insetRect.maxY))
            cross.move(to: CGPoint(x: insetRect.minX, y: midY))
            cross.addLine(to: CGPoint(x: insetRect.maxX, y: midY))
            context.stroke(
                cross,
                with: .color(KotoTheme.inkTertiary.opacity(0.40)),
                style: StrokeStyle(lineWidth: 1.1, dash: [6, 5])
            )
        }
        .allowsHitTesting(false)
    }

    private static func bakeStroke(_ samples: [InkSample]) -> BakedStroke {
        guard let first = samples.first else {
            return BakedStroke(samples: samples, finePath: Path(), mediumPath: Path(), thickPath: Path(), startDot: nil)
        }
        if samples.count == 1 {
            let r: CGFloat = 4.2
            let dot = Path(ellipseIn: CGRect(x: first.point.x - r, y: first.point.y - r, width: r * 2, height: r * 2))
            return BakedStroke(samples: samples, finePath: Path(), mediumPath: Path(), thickPath: Path(), startDot: dot)
        }

        var fine = Path()
        var medium = Path()
        var thick = Path()

        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let curr = samples[i]
            let dx = curr.point.x - prev.point.x
            let dy = curr.point.y - prev.point.y
            let dist = hypot(dx, dy)
            let dt = max(curr.timestamp - prev.timestamp, 0.004)
            let velocity = dist / CGFloat(dt)

            let startPt = prev.point
            let endPt: CGPoint
            let controlPt: CGPoint?
            if i + 1 < samples.count {
                let next = samples[i + 1]
                endPt = CGPoint(x: (curr.point.x + next.point.x) * 0.5, y: (curr.point.y + next.point.y) * 0.5)
                controlPt = curr.point
            } else {
                endPt = curr.point
                controlPt = nil
            }

            func append(to path: inout Path) {
                path.move(to: startPt)
                if let controlPt {
                    path.addQuadCurve(to: endPt, control: controlPt)
                } else {
                    path.addLine(to: endPt)
                }
            }

            if velocity > 950 {
                append(to: &fine)
            } else if velocity > 420 {
                append(to: &medium)
            } else {
                append(to: &thick)
            }
        }

        return BakedStroke(samples: samples, finePath: fine, mediumPath: medium, thickPath: thick, startDot: nil)
    }

    private func drawActiveStroke(_ samples: [InkSample], in context: inout GraphicsContext, color: Color) {
        guard let first = samples.first else { return }
        if samples.count == 1 {
            let r: CGFloat = 4.2
            let dot = Path(ellipseIn: CGRect(x: first.point.x - r, y: first.point.y - r, width: r * 2, height: r * 2))
            context.fill(dot, with: .color(color))
            return
        }

        var path = Path()
        path.move(to: first.point)
        for i in 1..<samples.count {
            let prev = samples[i - 1].point
            let curr = samples[i].point
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = samples.last?.point {
            path.addLine(to: last)
        }
        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: 6.4, lineCap: .round, lineJoin: .round)
        )

        if let tip = samples.last?.point {
            let glowR: CGFloat = 9
            let tipGlow = Path(ellipseIn: CGRect(x: tip.x - glowR, y: tip.y - glowR, width: glowR * 2, height: glowR * 2))
            context.fill(tipGlow, with: .color(color.opacity(0.20)))
        }
    }

    // MARK: - 65ms Snappy Post-Pen-Up Recognition

    private func scheduleRecognition(debounced: Bool) {
        recognitionTask?.cancel()
        let rawPoints = strokes.map { $0.samples.map(\.point) }
        guard !rawPoints.isEmpty else {
            latestRequestID &+= 1
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                candidates = []
            }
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
                strokes: rawPoints,
                database: db,
                limit: 12,
                strictStrokeCount: strict,
                requestID: requestID
            ) else {
                return
            }

            guard !Task.isCancelled, response.requestID == latestRequestID else { return }
            withAnimation(reduceMotion ? nil : Motion.nintendoSnap) {
                candidates = response.candidates
            }
        }
    }

    // MARK: - Bộ thủ Quick Picker

    private var radicalQuickPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(radicals, id: \.char) { item in
                            let isSelected = selectedRadical == item.char
                            Button {
                                HapticService.selection()
                                selectedRadical = item.char
                                Task {
                                    radicalKanji = (try? await dependencies.database?.fetchKanji(radicalChar: item.char, limit: 48)) ?? []
                                }
                            } label: {
                                VStack(spacing: 2) {
                                    Text(item.char)
                                        .font(KotoTheme.minchoFont(size: 20, weight: .bold))
                                        .foregroundStyle(isSelected ? .white : KotoTheme.inkPrimary)
                                    Text("\(item.count)")
                                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(isSelected ? .white.opacity(0.85) : KotoTheme.inkTertiary)
                                }
                                .frame(width: 44, height: 48)
                                .background(
                                    isSelected ? KotoTheme.aizomeIndigo : KotoTheme.editorialSurface,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isSelected ? KotoTheme.aizomeIndigo : KotoTheme.editorialSeparator, lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(.tactile)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }

                ScrollView {
                    if radicalKanji.isEmpty {
                        ContentUnavailableView(
                            "Chọn một bộ thủ",
                            systemImage: "square.grid.3x3",
                            description: Text("Chọn bộ thủ phía trên để xem nhanh các chữ Hán liên quan.")
                        )
                        .padding(.top, 32)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 10)], spacing: 10) {
                            ForEach(radicalKanji) { k in
                                Button {
                                    HapticService.impact(.light)
                                    composedText.append(k.literal)
                                    isShowingRadicalPicker = false
                                } label: {
                                    VStack(spacing: 3) {
                                        Text(k.literal)
                                            .font(KotoTheme.minchoFont(size: 26, weight: .bold))
                                            .foregroundStyle(KotoTheme.inkPrimary)
                                        if !k.hanViet.isEmpty {
                                            Text(k.hanViet)
                                                .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                                .foregroundStyle(KotoTheme.hanVietAccent)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 64)
                                    .nintendoCard(cornerRadius: 12)
                                }
                                .buttonStyle(.tactile)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                }
            }
            .padding(.top, 10)
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Tra theo Bộ thủ")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { isShowingRadicalPicker = false }
                }
            }
            .task {
                if radicals.isEmpty {
                    let loaded = (try? await dependencies.database?.fetchRadicalsSummary(limit: 64)) ?? []
                    radicals = loaded
                    if let first = loaded.first, selectedRadical == nil {
                        selectedRadical = first.char
                        radicalKanji = (try? await dependencies.database?.fetchKanji(radicalChar: first.char, limit: 48)) ?? []
                    }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }
}

#if os(iOS)
private struct PagePresentationSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
#endif
