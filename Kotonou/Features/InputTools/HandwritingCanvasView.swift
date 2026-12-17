import SwiftUI

/// Nintendo *Kanji Sonomama* tactile calligraphy pad for offline multi-Kanji & instant lookup.
/// - Places live candidate strip ABOVE the `Genkouyoushi` canvas so the hand never obscures suggestions.
/// - Uses 130ms trailing debounce, strict-stroke toggle, and velocity-sensitive sumi ink.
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
    @State private var candidates: [HandwritingSequenceCandidate] = []
    @State private var strictStrokeCount: Bool = false
    @State private var isEngineLoading = true
    @State private var recognitionTask: Task<Void, Never>?
    @State private var latestRequestID: UInt64 = 0
    @State private var canvasWipeScale: CGFloat = 1.0
    @State private var canvasWipeOpacity: Double = 1.0
    @State private var hapticPulse = 0
    @State private var isShowingRadicalPicker = false
    @State private var radicals: [(char: String, count: Int)] = []
    @State private var selectedRadical: String?
    @State private var radicalKanji: [KanjiEntry] = []

    public init(onSelectKanji: @escaping (String) -> Void) {
        self.onSelectKanji = onSelectKanji
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                composerHeader

                candidateStripAboveCanvas

                GeometryReader { geo in
                    let side = max(190, min(geo.size.width, geo.size.height, 340))
                    ZStack(alignment: .topLeading) {
                        KotoTheme.calligraphyPaper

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
                        .scaleEffect(canvasWipeScale)
                        .opacity(canvasWipeOpacity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    recognitionTask?.cancel()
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
                                        scheduleRecognition(debounced: true)
                                    }
                                }
                        )

                        if strokes.isEmpty && currentStroke.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "pencil.and.scribble")
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(KotoTheme.inkTertiary)
                                Text(composedText.isEmpty ? "Vẽ chữ Hán vào ô giấy" : "Viết tiếp chữ tiếp theo")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(KotoTheme.inkSecondary)
                            }
                            .frame(width: side, height: side)
                            .allowsHitTesting(false)
                        }

                        // Top-left live stroke count + Đúng số nét toggle pill inside canvas
                        HStack(spacing: 6) {
                            Text("\(strokes.count) nét")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .foregroundStyle(KotoTheme.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(KotoTheme.editorialSurface.opacity(0.92), in: Capsule())
                                .overlay(Capsule().strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1))

                            Button {
                                hapticPulse += 1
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
                                .background(
                                    strictStrokeCount ? KotoTheme.hanVietAccent : KotoTheme.editorialSurface.opacity(0.92),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(strictStrokeCount ? Color.clear : KotoTheme.editorialSeparator, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                    }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 2.0)
                    )
                    .background(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(KotoTheme.cardBottomLip)
                            .offset(y: 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: 350)

                bottomKeycapDock
            }
            .padding(.horizontal, KotoTheme.screenHorizontalPadding)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KotoTheme.editorialCanvas.ignoresSafeArea())
            .navigationTitle("Viết tay Hán tự")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: hapticPulse)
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

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        HapticService.selection()
                        isShowingRadicalPicker = true
                    } label: {
                        Label("Bộ thủ", systemImage: "square.grid.3x3")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(KotoTheme.aizomeIndigo)
                    }
                }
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
        }
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 440, minHeight: 590)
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
                        .font(KotoTheme.minchoFont(size: 24, weight: .bold))
                        .foregroundStyle(KotoTheme.inkPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !composedText.isEmpty {
                    Button {
                        hapticPulse += 1
                        HapticService.impact(.light)
                        composedText.removeLast()
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.subheadline)
                            .foregroundStyle(KotoTheme.inkSecondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xoá một ký tự")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(KotoTheme.editorialSeparator, lineWidth: 1.5)
            )

            Button {
                let target = !composedText.isEmpty ? composedText : (candidates.first?.text ?? "")
                guard !target.isEmpty else { return }
                hapticPulse += 1
                HapticService.selection()
                onSelectKanji(target)
                dismiss()
            } label: {
                Text("Tra cứu")
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 14)
                    .frame(height: 41)
            }
            .buttonStyle(.nintendoKeycap(color: KotoTheme.aizomeIndigo, foreground: .white, cornerRadius: 12))
            .disabled(composedText.isEmpty && candidates.isEmpty)
        }
    }

    // MARK: - 2. Live Candidate Strip Directly Above Canvas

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
                    .frame(height: 76)
                } else {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, cand in
                        let isTopMatch = (idx == 0)
                        let shortGloss = cand.entry.map { shortVietnameseGloss(for: $0) } ?? (cand.isDictionaryWord ? "Từ vựng" : "")
                        Button {
                            hapticPulse += 1
                            HapticService.selection()
                            composedText.append(cand.text)
                            wipeAndClearCanvas()
                        } label: {
                            VStack(spacing: 2) {
                                Text(cand.text)
                                    .font(KotoTheme.minchoFont(size: cand.isMultiChar ? 20 : 26, weight: .bold))
                                    .foregroundStyle(isTopMatch ? KotoTheme.aizomeIndigo : KotoTheme.inkPrimary)

                                if !cand.hanViet.isEmpty {
                                    Text(cand.hanViet)
                                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                                        .tracking(0.4)
                                        .foregroundStyle(KotoTheme.hanVietAccent)
                                        .lineLimit(1)
                                }

                                if !shortGloss.isEmpty {
                                    Text(shortGloss)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(KotoTheme.inkSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(minWidth: 64, maxWidth: cand.isMultiChar ? 120 : 84, minHeight: 74)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(KotoTheme.editorialSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        isTopMatch ? KotoTheme.hanVietAccent : KotoTheme.editorialSeparator,
                                        lineWidth: isTopMatch ? 2.0 : 1.5
                                    )
                            )
                            .background(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(isTopMatch ? KotoTheme.hanVietAccent.opacity(0.45) : KotoTheme.cardBottomLip)
                                    .offset(y: 2)
                            }
                            .padding(.bottom, 2)
                        }
                        .buttonStyle(.plain)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 82)
    }

    private func shortVietnameseGloss(for kanji: KanjiEntry) -> String {
        let stripped = VocabEntry.stripEnglishMarker(kanji.meaningVi)
        let firstPart = stripped.split(separator: ";").first.map(String.init) ?? stripped
        let subPart = firstPart.split(separator: ",").first.map(String.init) ?? firstPart
        let words = subPart.split(whereSeparator: \.isWhitespace).prefix(2)
        return words.joined(separator: " ")
    }

    // MARK: - 4. Chunky Bottom Keycap Dock

    private var bottomKeycapDock: some View {
        HStack(spacing: 10) {
            Button {
                if !strokes.isEmpty {
                    hapticPulse += 1
                    HapticService.impact(.light)
                    strokes.removeLast()
                    scheduleRecognition(debounced: false)
                }
            } label: {
                Label("Hoàn tác", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.nintendoKeycap(
                color: KotoTheme.editorialSurface,
                foreground: KotoTheme.inkPrimary,
                cornerRadius: 12
            ))
            .disabled(strokes.isEmpty)

            Button {
                hapticPulse += 1
                HapticService.impact(.light)
                wipeAndClearCanvas()
            } label: {
                Label("Xoá", systemImage: "trash")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.nintendoKeycap(
                color: KotoTheme.editorialSurface,
                foreground: KotoTheme.hanVietAccent,
                cornerRadius: 12
            ))
            .disabled(strokes.isEmpty)

            Button {
                let target = !composedText.isEmpty ? composedText : (candidates.first?.text ?? "")
                guard !target.isEmpty else { return }
                hapticPulse += 1
                HapticService.impact(.medium)
                onSelectKanji(target)
                dismiss()
            } label: {
                Label("Tra ngay", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.nintendoKeycap(
                color: KotoTheme.hanVietAccent,
                foreground: .white,
                cornerRadius: 12
            ))
            .disabled(composedText.isEmpty && candidates.isEmpty)
        }
    }

    private func wipeAndClearCanvas() {
        recognitionTask?.cancel()
        if !reduceMotion && !strokes.isEmpty {
            withAnimation(.easeIn(duration: 0.11)) {
                canvasWipeScale = 0.94
                canvasWipeOpacity = 0.0
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(115))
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

    // MARK: - Tapered Sumi Ink & Genkouyoushi Guides

    private var genkouyoushiGuide: some View {
        Canvas { context, size in
            let insetRect = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 20)
            context.stroke(
                Path(insetRect),
                with: .color(KotoTheme.editorialSeparator.opacity(0.65)),
                style: StrokeStyle(lineWidth: 1.0)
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
            let r: CGFloat = 3.8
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

            // Slow strokes / corners: 7.5pt; rapid flicks taper smoothly to 3.2pt
            let baseWidth = max(3.2, min(7.5, 7.5 - velocity * 0.0036))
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
            let glowR: CGFloat = 9
            let tipGlow = Path(ellipseIn: CGRect(x: tip.x - glowR, y: tip.y - glowR, width: glowR * 2, height: glowR * 2))
            context.fill(tipGlow, with: .color(color.opacity(0.20)))
        }
    }

    // MARK: - 180ms Trailing Debounced Off-Main Recognition

    private func scheduleRecognition(debounced: Bool) {
        recognitionTask?.cancel()
        let rawPoints = strokes.map { $0.map(\.point) }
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
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }

            if isEngineLoading {
                _ = await engine.warmUp(database: db)
                await MainActor.run { isEngineLoading = false }
            }
            guard !Task.isCancelled else { return }

            let latestRawPoints = strokes.map { $0.map(\.point) }
            guard !latestRawPoints.isEmpty else { return }

            guard let response = await engine.recognizeSequence(
                strokes: latestRawPoints,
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
                                    HapticService.selection()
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
