import Foundation
import PDFKit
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
    @Published var pdfPageIndex = 0
    @Published var pdfPageCount = 0

    private var pdfDocument: PDFDocument?
    private var pageAnnotations: [Int: PDFPageAnnotation] = [:]

    private let strokeStore = StrokeStore()
    private let sessionStore = SessionStore()
    private let shapeStore = ShapeStore()
    private let toolSettingsStore = ToolSettingsStore()
    private let pdfAnnotationStore = PDFAnnotationStore()

    var currentTool: PKTool {
        settings.makeTool(for: settings.selectedTool)
    }

    var hasPDFDocument: Bool { pdfDocument != nil && pdfPageCount > 0 }

    /// 설정·세션을 불러온다. 공유로 넘어온 문서/이미지가 있으면 true.
    @discardableResult
    func bootstrap() -> Bool {
        settings = toolSettingsStore.load()
        strokeStore.loadFromDisk()
        drawing = strokeStore.drawing
        shapes = shapeStore.load()
        pageAnnotations = pdfAnnotationStore.loadAll()

        if consumePendingShareIfNeeded() {
            return true
        }

        if let pdfData = sessionStore.loadPDFData(),
           let document = PDFDocument(data: pdfData),
           document.pageCount > 0 {
            pdfDocument = document
            pdfPageCount = document.pageCount
            let meta = sessionStore.loadMetadata()
            let page = min(max(meta?.pdfPageIndex ?? 0, 0), document.pageCount - 1)
            showPDFPage(page, resetViewport: false, saveCurrentPage: false)
            return false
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

    /// 공유 확장에서 넘긴 PDF/이미지를 불러온다. 성공 시 true.
    @discardableResult
    func consumePendingShareIfNeeded() -> Bool {
        if let pdfData = ShareHandoff.loadPendingPDF(),
           startWithPDFData(pdfData) {
            ShareHandoff.clearPendingPDF()
            ShareHandoff.clearPendingImage()
            isMenuOpen = false
            return true
        }
        guard let pending = ShareHandoff.loadPendingImage() else { return false }
        clearPDFDocument(keepAnnotations: false)
        setBackground(pending)
        ShareHandoff.clearPendingImage()
        isMenuOpen = false
        return true
    }

    func setBackground(_ image: UIImage) {
        clearPDFDocument(keepAnnotations: false)
        backgroundImage = image
        sessionStore.saveBackground(image)
        applyContentSize(resolvedContentSize(for: image), resetViewport: true)
    }

    /// 첫 화면에서 빈 흰 캔버스를 연다.
    func startBlankCanvas() {
        clearPDFDocument(keepAnnotations: false)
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
        clearPDFDocument(keepAnnotations: false)
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        backgroundImage = image
        sessionStore.saveBackground(image)
        applyContentSize(resolvedContentSize(for: image), resetViewport: true)
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
    }

    /// 파일/공유로 받은 PDF를 연다.
    @discardableResult
    func startWithPDFData(_ data: Data) -> Bool {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            saveMessage = "PDF를 열 수 없습니다."
            return false
        }
        clearPDFDocument(keepAnnotations: false)
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        sessionStore.clearBackground()
        sessionStore.savePDFData(data)
        pdfDocument = document
        pdfPageCount = document.pageCount
        pageAnnotations = [:]
        pdfAnnotationStore.clear()
        showPDFPage(0, resetViewport: true, saveCurrentPage: false)
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
        return true
    }

    @discardableResult
    func startWithPDFURL(_ url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let data = try? Data(contentsOf: url) else {
            saveMessage = "PDF를 읽을 수 없습니다."
            return false
        }
        return startWithPDFData(data)
    }

    func goToPreviousPDFPage() {
        guard hasPDFDocument, pdfPageIndex > 0 else { return }
        showPDFPage(pdfPageIndex - 1, resetViewport: true, saveCurrentPage: true)
    }

    func goToNextPDFPage() {
        guard hasPDFDocument, pdfPageIndex + 1 < pdfPageCount else { return }
        showPDFPage(pdfPageIndex + 1, resetViewport: true, saveCurrentPage: true)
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

    private func showPDFPage(_ index: Int, resetViewport: Bool, saveCurrentPage: Bool) {
        guard let document = pdfDocument, document.pageCount > 0 else { return }
        let page = min(max(index, 0), document.pageCount - 1)

        if saveCurrentPage {
            stashCurrentPageAnnotation()
        }

        guard let image = PDFPageRenderer.image(from: document, pageIndex: page) else {
            saveMessage = "PDF 페이지를 표시할 수 없습니다."
            return
        }

        pdfPageIndex = page
        backgroundImage = image
        sessionStore.saveBackground(image)
        applyContentSize(resolvedContentSize(for: image), resetViewport: resetViewport)
        restorePageAnnotation(page)
        persist()
    }

    private func stashCurrentPageAnnotation() {
        guard hasPDFDocument else { return }
        pageAnnotations[pdfPageIndex] = PDFPageAnnotation(
            drawingData: drawing.dataRepresentation(),
            shapes: shapes
        )
        pdfAnnotationStore.saveAll(pageAnnotations)
    }

    private func restorePageAnnotation(_ page: Int) {
        if let saved = pageAnnotations[page],
           let restored = try? PKDrawing(data: saved.drawingData) {
            drawing = restored
            shapes = saved.shapes
        } else {
            drawing = PKDrawing()
            shapes = []
        }
        selectedShapeID = nil
        canUndo = false
        canRedo = false
    }

    private func clearPDFDocument(keepAnnotations: Bool) {
        pdfDocument = nil
        pdfPageCount = 0
        pdfPageIndex = 0
        sessionStore.clearPDFData()
        if !keepAnnotations {
            pageAnnotations = [:]
            pdfAnnotationStore.clear()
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
        if hasPDFDocument {
            stashCurrentPageAnnotation()
        }
        strokeStore.replace(drawing)
        strokeStore.saveToDisk()
        shapeStore.save(shapes)
        toolSettingsStore.save(settings)
        sessionStore.saveMetadata(
            SessionMetadata(
                updatedAt: Date(),
                hasBackgroundImage: backgroundImage != nil,
                contentWidth: contentSize.width > 1 ? contentSize.width : nil,
                contentHeight: contentSize.height > 1 ? contentSize.height : nil,
                hasPDFDocument: hasPDFDocument,
                pdfPageIndex: pdfPageIndex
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
            saveMessage = hasPDFDocument ? "현재 페이지를 사진에 저장했습니다." : "사진에 저장했습니다."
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
