import Foundation
import PencilKit
import SwiftUI
import UIKit

@MainActor
final class DrawingSessionModel: ObservableObject {
    @Published var backgroundImage: UIImage?
    @Published var drawing = PKDrawing()
    @Published var settings = ToolSettings()
    @Published var isMenuOpen = false
    @Published var showClearConfirm = false
    @Published var showClearInkConfirm = false
    @Published var shapes: [WhiteRectShape] = []
    @Published var selectedShapeID: UUID?
    @Published var isPlacingWhiteRect = false
    /// C: 기기에 보이는 뷰 크기
    @Published var canvasSize: CGSize = .zero
    /// A: 배경·필기 레이어(B)의 콘텐츠 크기. 창 크기와 독립이다.
    @Published var contentSize: CGSize = .zero
    @Published var viewport = CanvasViewport()
    @Published var isSavingPhoto = false
    @Published var isPreparingShare = false
    @Published var saveMessage: String?
    @Published var shareImage: UIImage?
    @Published var canUndo = false
    @Published var canRedo = false

    private let strokeStore = StrokeStore()
    private let sessionStore = SessionStore()
    private let shapeStore = ShapeStore()
    private let toolSettingsStore = ToolSettingsStore()

    var currentTool: PKTool {
        settings.makeTool(for: settings.selectedTool)
    }

    /// 설정·세션을 불러온다. 공유로 넘어온 이미지가 있으면 true.
    @discardableResult
    func bootstrap() -> Bool {
        settings = toolSettingsStore.load()
        strokeStore.loadFromDisk()
        drawing = strokeStore.drawing
        shapes = shapeStore.load()
        if consumePendingShareIfNeeded() {
            return true
        }
        if let image = sessionStore.loadBackground() {
            backgroundImage = image
            applyContentSize(resolvedContentSize(for: image), resetViewport: false)
        } else if let meta = sessionStore.loadMetadata(),
                  let width = meta.contentWidth, let height = meta.contentHeight,
                  width > 1, height > 1 {
            contentSize = CGSize(width: width, height: height)
        }
        return false
    }

    /// 공유 확장에서 넘긴 이미지를 불러와 배경으로 설정. 성공 시 true.
    @discardableResult
    func consumePendingShareIfNeeded() -> Bool {
        guard let pending = ShareHandoff.loadPendingImage() else { return false }
        setBackground(pending)
        ShareHandoff.clearPendingImage()
        isMenuOpen = false
        return true
    }

    func setBackground(_ image: UIImage) {
        backgroundImage = image
        sessionStore.saveBackground(image)
        applyContentSize(resolvedContentSize(for: image), resetViewport: true)
    }

    /// 첫 화면에서 빈 흰 캔버스를 연다.
    func startBlankCanvas() {
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        backgroundImage = nil
        sessionStore.clearBackground()
        contentSize = .zero
        viewport.reset()
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
    }

    /// 첫 화면에서 고른 사진 위에 필기한다.
    func startWithPhoto(_ image: UIImage) {
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        setBackground(image)
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
    }

    /// C(뷰 크기)만 갱신한다. A(콘텐츠)는 바꾸지 않아 필기가 화면에 고정되지 않는다.
    func noteCanvasSize(_ size: CGSize) {
        canvasSize = size
        guard size.width > 1, size.height > 1 else { return }

        if contentSize.width < 1 || contentSize.height < 1 {
            if let image = backgroundImage {
                applyContentSize(resolvedContentSize(for: image), resetViewport: false)
            } else {
                applyContentSize(size, resetViewport: false)
            }
        }
    }

    private func resolvedContentSize(for image: UIImage) -> CGSize {
        let size = image.size
        guard size.width > 1, size.height > 1 else {
            return canvasSize.width > 1 ? canvasSize : CGSize(width: 1024, height: 768)
        }
        return size
    }

    private func applyContentSize(_ size: CGSize, resetViewport: Bool) {
        guard size.width > 1, size.height > 1 else { return }
        contentSize = size
        if resetViewport {
            viewport.reset()
        }
    }

    func persist() {
        strokeStore.replace(drawing)
        strokeStore.saveToDisk()
        shapeStore.save(shapes)
        toolSettingsStore.save(settings)
        sessionStore.saveMetadata(
            SessionMetadata(
                updatedAt: Date(),
                hasBackgroundImage: backgroundImage != nil,
                contentWidth: contentSize.width > 1 ? contentSize.width : nil,
                contentHeight: contentSize.height > 1 ? contentSize.height : nil
            )
        )
    }

    func persistSettings() {
        toolSettingsStore.save(settings)
    }

    func beginWhiteRectPlacement() {
        isPlacingWhiteRect = true
        settings.isDrawingEnabled = false
        isMenuOpen = false
        selectedShapeID = nil
    }

    func endWhiteRectPlacement() {
        isPlacingWhiteRect = false
    }

    func requestClearInk() {
        showClearInkConfirm = true
    }

    func clearInkConfirmed() {
        drawing = PKDrawing()
        persist()
    }

    func undo() {
        NotificationCenter.default.post(name: .laypenUndo, object: nil)
    }

    func redo() {
        NotificationCenter.default.post(name: .laypenRedo, object: nil)
    }

    func clearAllConfirmed() {
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        persist()
    }

    func composedAnnotationImage() -> UIImage? {
        let exportSize = contentSize.width > 1 ? contentSize : canvasSize
        guard exportSize.width > 1, exportSize.height > 1 else { return nil }
        return AnnotationExporter.compose(
            background: backgroundImage,
            shapes: shapes,
            drawing: drawing,
            canvasSize: exportSize
        )
    }

    func saveAnnotatedPhoto() async {
        guard !isSavingPhoto else { return }
        guard let image = composedAnnotationImage() else {
            saveMessage = AnnotationExportError.emptyCanvas.localizedDescription
            return
        }

        isSavingPhoto = true
        defer { isSavingPhoto = false }

        do {
            try await AnnotationExporter.saveToPhotoLibrary(image)
            saveMessage = "사진에 저장했습니다."
            isMenuOpen = false
        } catch {
            saveMessage = error.localizedDescription
        }
    }

    func prepareShare() async {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }

        guard let image = composedAnnotationImage() else {
            saveMessage = AnnotationExportError.emptyCanvas.localizedDescription
            return
        }
        shareImage = image
        isMenuOpen = false
    }
}

extension Notification.Name {
    static let laypenUndo = Notification.Name("laypen.undo")
    static let laypenRedo = Notification.Name("laypen.redo")
}
