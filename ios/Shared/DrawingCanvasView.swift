import SwiftUI
import PencilKit

struct DrawingCanvasView: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool
    @Binding var viewport: CanvasViewport
    /// A: 필기·배경 콘텐츠 크기. C(bounds)와 다를 수 있다.
    var contentSize: CGSize
    var tool: PKTool
    var isDrawingEnabled: Bool
    var inputMode: DrawingInputMode = .pen

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        // 다크모드에서 검정 잉크가 흰색으로 뒤집히는 것을 막는다.
        canvas.overrideUserInterfaceStyle = .light
        canvas.drawingPolicy = inputMode.allowsFingerDrawing ? .anyInput : .pencilOnly
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        canvas.tool = tool
        canvas.minimumZoomScale = CanvasViewport.minZoom
        canvas.maximumZoomScale = CanvasViewport.maxZoom
        canvas.bouncesZoom = true
        canvas.bounces = true
        canvas.alwaysBounceVertical = true
        canvas.alwaysBounceHorizontal = true
        canvas.isScrollEnabled = true
        canvas.isMultipleTouchEnabled = true
        canvas.drawingGestureRecognizer.isEnabled = isDrawingEnabled
        canvas.isUserInteractionEnabled = true
        context.coordinator.canvas = canvas
        context.coordinator.configureGestures(on: canvas)
        context.coordinator.observeUndoManager(canvas.undoManager)
        context.coordinator.publishUndoState()
        context.coordinator.applyContentSize(contentSize, on: canvas)

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.handleUndo),
            name: .laypenUndo,
            object: nil
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.handleRedo),
            name: .laypenRedo,
            object: nil
        )
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        canvas.overrideUserInterfaceStyle = .light
        if !context.coordinator.isMutatingDrawing, canvas.drawing != drawing {
            canvas.drawing = drawing
        }
        canvas.tool = tool
        canvas.drawingPolicy = inputMode.allowsFingerDrawing ? .anyInput : .pencilOnly
        canvas.drawingGestureRecognizer.isEnabled = isDrawingEnabled
        canvas.minimumZoomScale = CanvasViewport.minZoom
        canvas.maximumZoomScale = CanvasViewport.maxZoom
        context.coordinator.ensureScrollTouchCount(on: canvas)
        context.coordinator.applyContentSize(contentSize, on: canvas)

        context.coordinator.parent = self
        context.coordinator.canvas = canvas
        // 제스처로 바뀐 뷰포트를 다시 밀어 넣지 않는다.
        // fit/center 등 프로그램이 applyToken을 올린 경우에만 강제 적용.
        context.coordinator.applyProgrammaticViewportIfNeeded(on: canvas)
        context.coordinator.observeUndoManager(canvas.undoManager)
        context.coordinator.publishUndoState()
    }

    static func dismantleUIView(_ uiView: PKCanvasView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.tearDownDrawingGesture()
        coordinator.tearDownUndoObservers()
        coordinator.cancelHoldTimer()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: DrawingCanvasView
        weak var canvas: PKCanvasView?
        private weak var observedUndoManager: UndoManager?
        private var undoObserverTokens: [NSObjectProtocol] = []
        private var isApplyingExternalViewport = false
        private var lastAppliedViewportToken: UInt = .max
        private var didBindDrawingGesture = false

        /// 홀드→직선 스냅 상태
        private var holdTimer: Timer?
        private var lastGesturePoint: CGPoint?
        private var isStraightened = false
        private var straightenStart: CGPoint?
        private var strokeCountAtBegin = 0
        private var samplingStroke: PKStroke?
        /// 손을 뗀 직후 PencilKit이 획을 덮어쓰면 이 스냅샷으로 복구한다.
        private var pendingStraightCommit: PKDrawing?
        private(set) var isMutatingDrawing = false

        private let holdDuration: TimeInterval = 0.5
        private let moveResetThreshold: CGFloat = 4
        private let minStraightLength: CGFloat = 20
        private let straightThicknessScale: CGFloat = 0.82

        init(_ parent: DrawingCanvasView) {
            self.parent = parent
        }

        func configureGestures(on canvas: PKCanvasView) {
            ensureScrollTouchCount(on: canvas)
            guard !didBindDrawingGesture else { return }
            canvas.drawingGestureRecognizer.addTarget(self, action: #selector(handleDrawingGesture(_:)))
            didBindDrawingGesture = true
        }

        func ensureScrollTouchCount(on canvas: PKCanvasView) {
            let drawing = canvas.drawingGestureRecognizer
            let oneFingerScroll = parent.inputMode.usesOneFingerCanvasScroll
            for recognizer in canvas.gestureRecognizers ?? [] {
                guard let pan = recognizer as? UIPanGestureRecognizer else { continue }
                // 필기용 제스처는 건드리지 않는다. 스크롤은 화면을 손가락으로 끄는 방향.
                if pan === drawing { continue }
                if oneFingerScroll {
                    // 펜 / 손+펜: 한·두 손가락으로 화면을 끈다.
                    pan.minimumNumberOfTouches = 1
                    pan.maximumNumberOfTouches = 2
                } else {
                    // 손: 한 손가락은 필기, 두 손가락으로 화면을 끈다.
                    pan.minimumNumberOfTouches = 2
                    pan.maximumNumberOfTouches = 2
                }
            }
        }

        func tearDownDrawingGesture() {
            canvas?.drawingGestureRecognizer.removeTarget(self, action: #selector(handleDrawingGesture(_:)))
            didBindDrawingGesture = false
        }

        // MARK: - Hold to straighten (GoodNotes-style)

        @objc private func handleDrawingGesture(_ gesture: UIGestureRecognizer) {
            guard parent.isDrawingEnabled else { return }
            if parent.tool is PKEraserTool || parent.tool is PKLassoTool {
                cancelHoldTimer()
                return
            }

            let location = gesture.location(in: canvas)

            switch gesture.state {
            case .began:
                resetStraightenState()
                strokeCountAtBegin = canvas?.drawing.strokes.count ?? 0
                if let canvas {
                    straightenStart = contentPoint(from: location, in: canvas)
                }
                lastGesturePoint = location
                scheduleHoldTimer()

            case .changed:
                if isStraightened {
                    enforceStraightStroke(endViewPoint: location)
                } else if let last = lastGesturePoint {
                    let moved = hypot(location.x - last.x, location.y - last.y)
                    if moved >= moveResetThreshold {
                        lastGesturePoint = location
                        scheduleHoldTimer()
                    }
                } else {
                    lastGesturePoint = location
                    scheduleHoldTimer()
                }

            case .ended, .cancelled, .failed:
                if isStraightened {
                    enforceStraightStroke(endViewPoint: location)
                    pendingStraightCommit = canvas?.drawing
                    resetStraightenState(clearPending: false)
                } else {
                    resetStraightenState()
                }

            default:
                break
            }
        }

        private func scheduleHoldTimer() {
            cancelHoldTimer()
            holdTimer = Timer.scheduledTimer(withTimeInterval: holdDuration, repeats: false) { [weak self] _ in
                self?.snapCurrentStrokeToStraightLine()
            }
        }

        func cancelHoldTimer() {
            holdTimer?.invalidate()
            holdTimer = nil
        }

        private func resetStraightenState(clearPending: Bool = true) {
            cancelHoldTimer()
            isStraightened = false
            straightenStart = nil
            samplingStroke = nil
            lastGesturePoint = nil
            strokeCountAtBegin = 0
            if clearPending {
                pendingStraightCommit = nil
            }
        }

        private func snapCurrentStrokeToStraightLine() {
            guard let canvas,
                  canvas.drawingGestureRecognizer.state == .changed
                    || canvas.drawingGestureRecognizer.state == .began else { return }
            guard !(parent.tool is PKEraserTool) else { return }

            let endView = canvas.drawingGestureRecognizer.location(in: canvas)
            let end = contentPoint(from: endView, in: canvas)

            // 이번 제스처로 생긴 획만 대상으로 한다 (이전 필기는 prefix로 보존).
            let strokes = canvas.drawing.strokes
            let start: CGPoint
            if strokes.count > strokeCountAtBegin {
                let current = strokes[strokeCountAtBegin]
                samplingStroke = current
                start = StrokeStraightener.pathStart(of: current)
            } else if let began = straightenStart {
                start = began
            } else {
                return
            }

            straightenStart = start
            guard hypot(end.x - start.x, end.y - start.y) >= minStraightLength else { return }

            isStraightened = true
            enforceStraightStroke(endViewPoint: endView)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        /// 이전 획은 그대로 두고, 이번 제스처 획만 직선 하나로 유지한다.
        private func enforceStraightStroke(endViewPoint: CGPoint) {
            guard isStraightened, let start = straightenStart, let canvas else { return }
            guard let tool = inkingTool else { return }
            let end = contentPoint(from: endViewPoint, in: canvas)

            if samplingStroke == nil, canvas.drawing.strokes.count > strokeCountAtBegin {
                samplingStroke = canvas.drawing.strokes[strokeCountAtBegin]
            }

            let preserved = Array(canvas.drawing.strokes.prefix(strokeCountAtBegin))
            let straight = StrokeStraightener.makeLine(
                from: start,
                to: end,
                tool: tool,
                samplingStroke: samplingStroke,
                thicknessScale: straightThicknessScale
            )

            isMutatingDrawing = true
            canvas.drawing = PKDrawing(strokes: preserved + [straight])
            parent.drawing = canvas.drawing
            isMutatingDrawing = false
            publishUndoState()
        }

        private var inkingTool: PKInkingTool? {
            parent.tool as? PKInkingTool
        }

        private func contentPoint(from viewPoint: CGPoint, in canvas: PKCanvasView) -> CGPoint {
            let scale = max(canvas.zoomScale, 0.01)
            return CGPoint(
                x: (viewPoint.x + canvas.contentOffset.x) / scale,
                y: (viewPoint.y + canvas.contentOffset.y) / scale
            )
        }

        // MARK: - Viewport

        /// A(콘텐츠 크기)를 PKCanvasView에 반영. C(bounds)와 다를 수 있다.
        func applyContentSize(_ size: CGSize, on canvas: PKCanvasView) {
            guard size.width > 1, size.height > 1 else { return }
            if abs(canvas.contentSize.width - size.width) > 1
                || abs(canvas.contentSize.height - size.height) > 1 {
                isApplyingExternalViewport = true
                canvas.contentSize = size
                isApplyingExternalViewport = false
            }
        }

        /// 앱이 요청한 뷰포트만 캔버스에 반영 (핀치/팬은 캔버스→바인딩 단방향)
        func applyProgrammaticViewportIfNeeded(on canvas: PKCanvasView) {
            let token = parent.viewport.applyToken
            guard token != lastAppliedViewportToken else { return }
            lastAppliedViewportToken = token

            isApplyingExternalViewport = true
            applyContentSize(parent.contentSize, on: canvas)
            let zoom = min(
                CanvasViewport.maxZoom,
                max(CanvasViewport.minZoom, parent.viewport.zoomScale)
            )
            canvas.setZoomScale(zoom, animated: false)
            applyCenterInset(on: canvas)
            let clamped = clampContentOffset(parent.viewport.contentOffset, on: canvas)
            canvas.setContentOffset(clamped, animated: false)
            isApplyingExternalViewport = false
        }

        private func applyCenterInset(on canvas: PKCanvasView) {
            let scaledW = canvas.contentSize.width * canvas.zoomScale
            let scaledH = canvas.contentSize.height * canvas.zoomScale
            let insetX = max(0, (canvas.bounds.width - scaledW) / 2)
            let insetY = max(0, (canvas.bounds.height - scaledH) / 2)
            let inset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
            if canvas.contentInset != inset {
                canvas.contentInset = inset
            }
        }

        private func clampContentOffset(_ offset: CGPoint, on canvas: PKCanvasView) -> CGPoint {
            let minOffsetX = -canvas.contentInset.left
            let minOffsetY = -canvas.contentInset.top
            let maxOffsetX = max(
                minOffsetX,
                canvas.contentSize.width * canvas.zoomScale - canvas.bounds.width + canvas.contentInset.right
            )
            let maxOffsetY = max(
                minOffsetY,
                canvas.contentSize.height * canvas.zoomScale - canvas.bounds.height + canvas.contentInset.bottom
            )
            return CGPoint(
                x: min(max(minOffsetX, offset.x), maxOffsetX),
                y: min(max(minOffsetY, offset.y), maxOffsetY)
            )
        }

        private func publishViewport(from scrollView: UIScrollView) {
            guard !isApplyingExternalViewport else { return }
            // 아직 캔버스에 안 반영된 프로그램 요청을 덮어쓰지 않는다.
            guard parent.viewport.applyToken == lastAppliedViewportToken else { return }

            var next = parent.viewport
            next.zoomScale = scrollView.zoomScale
            next.contentOffset = scrollView.contentOffset
            guard parent.viewport.zoomScale != next.zoomScale
                || parent.viewport.contentOffset != next.contentOffset else { return }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.parent.viewport.applyToken == self.lastAppliedViewportToken else { return }
                if self.parent.viewport.zoomScale != next.zoomScale
                    || self.parent.viewport.contentOffset != next.contentOffset {
                    self.parent.viewport = next
                }
            }
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            // 줌 중에만 inset을 갱신한다. 스크롤마다 바꾸면 첫 터치에 화면이 옆으로 뛴다.
            if let canvas = scrollView as? PKCanvasView {
                isApplyingExternalViewport = true
                applyCenterInset(on: canvas)
                isApplyingExternalViewport = false
            }
            publishViewport(from: scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            publishViewport(from: scrollView)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isMutatingDrawing else { return }

            if let pending = pendingStraightCommit {
                // 손을 뗀 뒤 PK가 직선을 지우고 임시 획을 넣는 경우 복구
                pendingStraightCommit = nil
                isMutatingDrawing = true
                canvasView.drawing = pending
                parent.drawing = pending
                isMutatingDrawing = false
                publishUndoState()
                return
            }

            if isStraightened {
                let point = canvasView.drawingGestureRecognizer.location(in: canvasView)
                enforceStraightStroke(endViewPoint: point)
                return
            }

            parent.drawing = canvasView.drawing
            publishUndoState()
        }

        @objc func handleUndo() {
            canvas?.undoManager?.undo()
            publishUndoState()
        }

        @objc func handleRedo() {
            canvas?.undoManager?.redo()
            publishUndoState()
        }

        func observeUndoManager(_ undoManager: UndoManager?) {
            guard observedUndoManager !== undoManager else { return }
            tearDownUndoObservers()
            observedUndoManager = undoManager
            guard let undoManager else { return }

            let names: [Notification.Name] = [
                .NSUndoManagerDidUndoChange,
                .NSUndoManagerDidRedoChange,
                .NSUndoManagerDidCloseUndoGroup,
                .NSUndoManagerCheckpoint
            ]
            for name in names {
                let token = NotificationCenter.default.addObserver(
                    forName: name,
                    object: undoManager,
                    queue: .main
                ) { [weak self] _ in
                    self?.publishUndoState()
                }
                undoObserverTokens.append(token)
            }
        }

        func tearDownUndoObservers() {
            for token in undoObserverTokens {
                NotificationCenter.default.removeObserver(token)
            }
            undoObserverTokens.removeAll()
            observedUndoManager = nil
        }

        func publishUndoState() {
            let manager = canvas?.undoManager
            let nextUndo = manager?.canUndo ?? false
            let nextRedo = manager?.canRedo ?? false
            guard parent.canUndo != nextUndo || parent.canRedo != nextRedo else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.parent.canUndo != nextUndo {
                    self.parent.canUndo = nextUndo
                }
                if self.parent.canRedo != nextRedo {
                    self.parent.canRedo = nextRedo
                }
            }
        }
    }
}

struct AnnotatedCanvas: View {
    @Binding var drawing: PKDrawing
    @Binding var shapes: [WhiteRectShape]
    @Binding var selectedShapeID: UUID?
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool
    @Binding var viewport: CanvasViewport
    /// A: 배경·필기 콘텐츠 크기
    var contentSize: CGSize
    var tool: PKTool
    var isDrawingEnabled: Bool
    var inputMode: DrawingInputMode = .pen
    var isPlacingWhiteRect: Bool
    var backgroundImage: UIImage?
    var onShapesChanged: () -> Void
    var onWhiteRectPlacementFinished: () -> Void
    var onCanvasSizeChange: ((CGSize) -> Void)?

    var body: some View {
        GeometryReader { geo in
            // C: 실제로 보이는 영역
            let viewSize = geo.size
            let world = contentSize.width > 1 ? contentSize : viewSize

            ZStack(alignment: .topLeading) {
                // 배경은 A 좌표. C를 스크롤하면 viewport로 필기·상자와 같이 움직인다.
                transformedContent(size: world, viewSize: viewSize) {
                    if let backgroundImage {
                        Image(uiImage: backgroundImage)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Color.white
                    }
                }
                .allowsHitTesting(false)

                transformedContent(size: world, viewSize: viewSize) {
                    WhiteboardLayer(
                        shapes: $shapes,
                        selectedID: $selectedShapeID,
                        isDrawingEnabled: isDrawingEnabled,
                        isPlacing: isPlacingWhiteRect,
                        onPlacementFinished: onWhiteRectPlacementFinished,
                        onShapesChanged: onShapesChanged
                    )
                }
                .allowsHitTesting(isPlacingWhiteRect || !isDrawingEnabled)
                .zIndex(isPlacingWhiteRect ? 3 : (isDrawingEnabled ? 0 : 2))

                // PKCanvasView bounds = C, contentSize = A
                DrawingCanvasView(
                    drawing: $drawing,
                    canUndo: $canUndo,
                    canRedo: $canRedo,
                    viewport: $viewport,
                    contentSize: world,
                    tool: tool,
                    isDrawingEnabled: isDrawingEnabled && !isPlacingWhiteRect,
                    inputMode: inputMode
                )
                .frame(width: viewSize.width, height: viewSize.height)
                .allowsHitTesting(!isPlacingWhiteRect)
                .zIndex(1)
            }
            .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
            .clipped()
            .background(Color(uiColor: .secondarySystemBackground))
            .onAppear {
                DispatchQueue.main.async {
                    onCanvasSizeChange?(viewSize)
                }
            }
            .onChange(of: viewSize) { _, newSize in
                DispatchQueue.main.async {
                    onCanvasSizeChange?(newSize)
                }
            }
        }
    }

    private func transformedContent<Content: View>(
        size: CGSize,
        viewSize: CGSize,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .scaleEffect(viewport.zoomScale, anchor: .topLeading)
            // UIScrollView와 동일: contentInset 보정은 contentOffset(음수)에 이미 들어 있다.
            .offset(x: -viewport.contentOffset.x, y: -viewport.contentOffset.y)
            .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
            .clipped()
    }
}
