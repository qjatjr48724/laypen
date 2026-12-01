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
    @Published var pdfNavigationMode: PDFNavigationMode = .continuous
    @Published var pdfSpreadMode: PDFSpreadMode = .single
    /// PDF·파일 화면 비율(1…200). 100 = 콘텐츠 1x. 기본 100.
    @Published var displayScalePercent: Int = CanvasViewport.defaultScalePercent
    @Published var libraryDocuments: [LibraryDocument] = []
    @Published private(set) var currentDocumentID: UUID?

    private var pdfDocument: PDFDocument?
    private var pageAnnotations: [Int: PDFPageAnnotation] = [:]
    private var visiblePageFrames: [PDFPageFrame] = []
    private var documentKind: LibraryDocumentKind = .blank
    private var documentTitle = "빈 화면"
    private var pdfData: Data?
    private var shouldFitViewportOnNextLayout = false

    private let strokeStore = StrokeStore()
    private let sessionStore = SessionStore()
    private let shapeStore = ShapeStore()
    private let toolSettingsStore = ToolSettingsStore()
    private let pdfAnnotationStore = PDFAnnotationStore()
    private let library = DocumentLibrary.shared

    var currentTool: PKTool {
        settings.makeTool(for: settings.selectedTool)
    }

    var hasPDFDocument: Bool { pdfDocument != nil && pdfPageCount > 0 }

    /// 설정·세션을 불러온다. 공유로 넘어온 문서/이미지가 있으면 true.
    @discardableResult
    func bootstrap() -> Bool {
        settings = toolSettingsStore.load()
        refreshLibrary()

        if consumePendingShareIfNeeded() {
            return true
        }

        // 활성 세션이 있으면 이어서, 없으면 홈에서 고르도록 비운다.
        strokeStore.loadFromDisk()
        drawing = strokeStore.drawing
        shapes = shapeStore.load()
        pageAnnotations = pdfAnnotationStore.loadAll()

        if let pdfData = sessionStore.loadPDFData(),
           let document = PDFDocument(data: pdfData),
           document.pageCount > 0 {
            self.pdfData = pdfData
            pdfDocument = document
            pdfPageCount = document.pageCount
            documentKind = .pdf
            documentTitle = "PDF"
            ensureCurrentDocument(kind: .pdf, title: documentTitle)
            let meta = sessionStore.loadMetadata()
            pdfNavigationMode = meta?.pdfNavigationMode ?? .continuous
            pdfSpreadMode = meta?.pdfSpreadMode ?? .single
            displayScalePercent = clampedScalePercent(meta?.displayScalePercent ?? CanvasViewport.defaultScalePercent)
            let page = min(max(meta?.pdfPageIndex ?? 0, 0), document.pageCount - 1)
            rebuildPDFDisplay(focusPage: page, resetViewport: false, saveCurrent: false)
            return false
        }

        if let image = sessionStore.loadBackground() {
            backgroundImage = image
            documentKind = .photo
            documentTitle = "사진"
            ensureCurrentDocument(kind: .photo, title: documentTitle)
            applyContentSize(resolvedContentSize(for: image), resetViewport: false)
        } else if let meta = sessionStore.loadMetadata(),
                  let width = meta.contentWidth, let height = meta.contentHeight,
                  width > 1, height > 1 {
            contentSize = CGSize(width: width, height: height)
            documentKind = .blank
            documentTitle = "빈 화면"
            ensureCurrentDocument(kind: .blank, title: documentTitle)
        }
        return false
    }

    func refreshLibrary() {
        libraryDocuments = library.list()
    }

    /// 공유 확장에서 넘긴 PDF/이미지를 불러온다. 성공 시 true.
    @discardableResult
    func consumePendingShareIfNeeded() -> Bool {
        if let pdfData = ShareHandoff.loadPendingPDF(),
           startWithPDFData(pdfData, title: "공유 PDF") {
            ShareHandoff.clearPendingPDF()
            ShareHandoff.clearPendingImage()
            isMenuOpen = false
            return true
        }
        guard let pending = ShareHandoff.loadPendingImage() else { return false }
        startWithPhoto(pending, title: "공유 사진")
        ShareHandoff.clearPendingImage()
        isMenuOpen = false
        return true
    }

    /// 첫 화면으로 돌아갈 때 현재 문서를 라이브러리에 남긴다.
    func returnToHome() {
        persist()
        isMenuOpen = false
        isPlacingWhiteRect = false
        refreshLibrary()
    }

    /// 첫 화면에서 빈 흰 캔버스를 연다.
    func startBlankCanvas() {
        beginNewDocument(kind: .blank, title: blankTitle())
        clearPDFDocument(keepAnnotations: false)
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        backgroundImage = nil
        sessionStore.clearBackground()
        sessionStore.clearPDFData()
        contentSize = .zero
        viewport.reset()
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
    }

    /// 사진 위에 필기한다.
    func startWithPhoto(_ image: UIImage, title: String? = nil) {
        beginNewDocument(kind: .photo, title: title ?? photoTitle())
        clearPDFDocument(keepAnnotations: false)
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        backgroundImage = image
        displayScalePercent = CanvasViewport.defaultScalePercent
        sessionStore.clearPDFData()
        sessionStore.saveBackground(image)
        applyContentSize(resolvedContentSize(for: image), resetViewport: true)
        isMenuOpen = false
        isPlacingWhiteRect = false
        persist()
    }

    /// 파일/공유로 받은 PDF를 연다.
    @discardableResult
    func startWithPDFData(_ data: Data, title: String? = nil) -> Bool {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            saveMessage = "PDF를 열 수 없습니다."
            return false
        }
        beginNewDocument(kind: .pdf, title: title ?? "PDF")
        clearPDFDocument(keepAnnotations: false)
        drawing = PKDrawing()
        shapes = []
        selectedShapeID = nil
        sessionStore.clearBackground()
        pdfData = data
        sessionStore.savePDFData(data)
        pdfDocument = document
        pdfPageCount = document.pageCount
        pageAnnotations = [:]
        pdfAnnotationStore.clear()
        pdfNavigationMode = .continuous
        pdfSpreadMode = .single
        displayScalePercent = CanvasViewport.defaultScalePercent
        rebuildPDFDisplay(focusPage: 0, resetViewport: true, saveCurrent: false)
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
        let title = url.deletingPathExtension().lastPathComponent
        return startWithPDFData(data, title: title.isEmpty ? "PDF" : title)
    }

    @discardableResult
    func startWithFileURL(_ url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let title = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let data = try? Data(contentsOf: url) else {
                saveMessage = "PDF를 읽을 수 없습니다."
                return false
            }
            return startWithPDFData(data, title: title.isEmpty ? "PDF" : title)
        }
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            saveMessage = "파일을 열 수 없습니다."
            return false
        }
        startWithPhoto(image, title: title.isEmpty ? "사진" : title)
        return true
    }

    @discardableResult
    func openLibraryDocument(_ document: LibraryDocument) -> Bool {
        persist()
        guard let folder = library.documentURL(for: document.id) else { return false }

        currentDocumentID = document.id
        documentKind = document.kind
        documentTitle = document.title
        isMenuOpen = false
        isPlacingWhiteRect = false
        selectedShapeID = nil
        viewport.reset()

        switch document.kind {
        case .pdf:
            let pdfURL = folder.appendingPathComponent("document.pdf")
            guard let data = try? Data(contentsOf: pdfURL),
                  let pdf = PDFDocument(data: data), pdf.pageCount > 0 else {
                saveMessage = "저장된 PDF를 열 수 없습니다."
                return false
            }
            pdfData = data
            pdfDocument = pdf
            pdfPageCount = pdf.pageCount
            pageAnnotations = loadPageAnnotations(from: folder)
            pdfNavigationMode = document.pdfNavigationMode
            pdfSpreadMode = document.pdfSpreadMode
            displayScalePercent = clampedScalePercent(document.displayScalePercent)
            sessionStore.savePDFData(data)
            let page = min(max(document.pdfPageIndex, 0), pdf.pageCount - 1)
            rebuildPDFDisplay(focusPage: page, resetViewport: true, saveCurrent: false)
        case .photo, .blank:
            clearPDFDocument(keepAnnotations: false)
            pdfData = nil
            sessionStore.clearPDFData()
            let backgroundURL = folder.appendingPathComponent("background.jpg")
            if let data = try? Data(contentsOf: backgroundURL),
               let image = UIImage(data: data) {
                backgroundImage = image
                sessionStore.saveBackground(image)
                applyContentSize(resolvedContentSize(for: image), resetViewport: true)
            } else {
                backgroundImage = nil
                sessionStore.clearBackground()
                if let width = document.contentWidth, let height = document.contentHeight,
                   width > 1, height > 1 {
                    contentSize = CGSize(width: width, height: height)
                } else {
                    contentSize = .zero
                }
            }
            let drawingURL = folder.appendingPathComponent("drawing.drawing")
            if let data = try? Data(contentsOf: drawingURL),
               let restored = try? PKDrawing(data: data) {
                drawing = restored
            } else {
                drawing = PKDrawing()
            }
            let shapesURL = folder.appendingPathComponent("shapes.json")
            if let data = try? Data(contentsOf: shapesURL),
               let restored = try? JSONDecoder().decode([WhiteRectShape].self, from: data) {
                shapes = restored
            } else {
                shapes = []
            }
        }

        persist()
        refreshLibrary()
        return true
    }

    func deleteLibraryDocument(_ document: LibraryDocument) {
        if currentDocumentID == document.id {
            currentDocumentID = nil
        }
        library.remove(id: document.id)
        refreshLibrary()
    }

    func goToPreviousPDFPage() {
        guard hasPDFDocument, pdfNavigationMode == .paginated else { return }
        let step = pdfSpreadMode == .twoPage ? 2 : 1
        let next = max(0, pdfPageIndex - step)
        guard next != pdfPageIndex else { return }
        rebuildPDFDisplay(focusPage: next, resetViewport: true, saveCurrent: true)
    }

    func goToNextPDFPage() {
        guard hasPDFDocument, pdfNavigationMode == .paginated else { return }
        let step = pdfSpreadMode == .twoPage ? 2 : 1
        let next = min(pdfPageCount - 1, pdfPageIndex + step)
        guard next != pdfPageIndex else { return }
        rebuildPDFDisplay(focusPage: next, resetViewport: true, saveCurrent: true)
    }

    func setPDFNavigationMode(_ mode: PDFNavigationMode) {
        guard hasPDFDocument, mode != pdfNavigationMode else { return }
        rebuildPDFDisplay(focusPage: pdfPageIndex, resetViewport: true, saveCurrent: true) {
            self.pdfNavigationMode = mode
        }
    }

    func setPDFSpreadMode(_ mode: PDFSpreadMode) {
        guard hasPDFDocument, mode != pdfSpreadMode else { return }
        rebuildPDFDisplay(focusPage: pdfPageIndex, resetViewport: true, saveCurrent: true) {
            self.pdfSpreadMode = mode
        }
    }

    func setDisplayScalePercent(_ percent: Int) {
        let next = clampedScalePercent(percent)
        guard next != displayScalePercent else {
            applyDisplayScale()
            return
        }
        displayScalePercent = next
        applyDisplayScale()
        persistSettings()
        persist()
    }

    /// 연속 스크롤 중 뷰포트 위치로 현재 쪽을 갱신한다.
    func updatePDFPageIndexFromViewport() {
        guard hasPDFDocument, pdfNavigationMode == .continuous, !visiblePageFrames.isEmpty else { return }
        let focusY = (viewport.contentOffset.y + canvasSize.height * 0.35) / max(viewport.zoomScale, 0.01)
        var best = visiblePageFrames[0]
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for frame in visiblePageFrames {
            let distance = abs(frame.rect.midY - focusY)
            if distance < bestDistance {
                bestDistance = distance
                best = frame
            }
        }
        if pdfPageIndex != best.pageIndex {
            pdfPageIndex = best.pageIndex
        }
    }

    /// C(뷰 크기)만 갱신한다. A(콘텐츠)는 바꾸지 않아 필기가 화면에 고정되지 않는다.
    func noteCanvasSize(_ size: CGSize) {
        let sizeChanged = abs(canvasSize.width - size.width) > 0.5
            || abs(canvasSize.height - size.height) > 0.5
        if sizeChanged {
            canvasSize = size
        }
        guard size.width > 1, size.height > 1 else { return }

        if contentSize.width < 1 || contentSize.height < 1 {
            if let image = backgroundImage {
                applyContentSize(resolvedContentSize(for: image), resetViewport: false)
            } else {
                applyContentSize(size, resetViewport: false)
            }
        }

        guard shouldFitViewportOnNextLayout, contentSize.width > 1, contentSize.height > 1 else { return }
        shouldFitViewportOnNextLayout = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async {
                self.applyDisplayScale()
            }
        }
    }

    private func beginNewDocument(kind: LibraryDocumentKind, title: String) {
        persist()
        currentDocumentID = UUID()
        documentKind = kind
        documentTitle = title
    }

    private func ensureCurrentDocument(kind: LibraryDocumentKind, title: String) {
        if currentDocumentID == nil {
            currentDocumentID = UUID()
        }
        documentKind = kind
        documentTitle = title
    }

    private func rebuildPDFDisplay(
        focusPage: Int,
        resetViewport: Bool,
        saveCurrent: Bool,
        mutateModes: (() -> Void)? = nil
    ) {
        guard let document = pdfDocument, document.pageCount > 0 else { return }

        if saveCurrent {
            stashVisiblePDFAnnotations()
        }
        mutateModes?()

        let page = min(max(focusPage, 0), document.pageCount - 1)
        let layout = PDFPageRenderer.layout(
            document: document,
            navigation: pdfNavigationMode,
            spread: pdfSpreadMode,
            focusPage: page
        )
        guard !layout.frames.isEmpty else {
            saveMessage = "PDF 페이지를 표시할 수 없습니다."
            return
        }

        // 여러 페이지를 한 장에 그릴 때는 메모리를 아끼기 위해 스케일 1을 쓴다.
        let renderScale: CGFloat = layout.frames.count > 1 ? 1 : UIScreen.main.scale
        guard let image = PDFPageRenderer.compositeImage(
            document: document,
            frames: layout.frames,
            canvasSize: layout.size,
            scale: renderScale
        ) else {
            saveMessage = "PDF 페이지를 표시할 수 없습니다."
            return
        }

        pdfPageIndex = page
        visiblePageFrames = layout.frames
        backgroundImage = image
        sessionStore.saveBackground(image)
        applyContentSize(layout.size, resetViewport: resetViewport)
        restoreVisiblePDFAnnotations()
        persist()
    }

    private func stashVisiblePDFAnnotations() {
        guard hasPDFDocument, !visiblePageFrames.isEmpty else {
            if hasPDFDocument {
                pageAnnotations[pdfPageIndex] = PDFPageAnnotation(
                    drawingData: drawing.dataRepresentation(),
                    shapes: shapes
                )
                pdfAnnotationStore.saveAll(pageAnnotations)
            }
            return
        }

        let drawings = PDFAnnotationLayout.splitDrawing(drawing, frames: visiblePageFrames)
        let shapeBuckets = PDFAnnotationLayout.splitShapes(shapes, frames: visiblePageFrames)
        for frame in visiblePageFrames {
            let pageDrawing = drawings[frame.pageIndex] ?? PKDrawing()
            pageAnnotations[frame.pageIndex] = PDFPageAnnotation(
                drawingData: pageDrawing.dataRepresentation(),
                shapes: shapeBuckets[frame.pageIndex] ?? []
            )
        }
        pdfAnnotationStore.saveAll(pageAnnotations)
    }

    private func restoreVisiblePDFAnnotations() {
        drawing = PDFAnnotationLayout.mergedDrawing(annotations: pageAnnotations, frames: visiblePageFrames)
        shapes = PDFAnnotationLayout.mergedShapes(annotations: pageAnnotations, frames: visiblePageFrames)
        selectedShapeID = nil
        canUndo = false
        canRedo = false
    }

    private func clearPDFDocument(keepAnnotations: Bool) {
        pdfDocument = nil
        pdfPageCount = 0
        pdfPageIndex = 0
        pdfData = nil
        visiblePageFrames = []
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
        guard resetViewport else { return }
        shouldFitViewportOnNextLayout = true
        if canvasSize.width > 1, canvasSize.height > 1 {
            applyDisplayScale()
        } else {
            viewport.reset()
            viewport.zoomScale = CGFloat(displayScalePercent) / 100
        }
    }

    private func applyDisplayScale() {
        guard contentSize.width > 1, contentSize.height > 1 else { return }
        guard canvasSize.width > 1, canvasSize.height > 1 else {
            shouldFitViewportOnNextLayout = true
            return
        }
        viewport.applyDisplayPercent(displayScalePercent, content: contentSize, in: canvasSize)
    }

    private func clampedScalePercent(_ percent: Int) -> Int {
        min(CanvasViewport.maxScalePercent, max(CanvasViewport.minScalePercent, percent))
    }

    private func photoTitle() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M/d HH:mm"
        return "사진 \(formatter.string(from: Date()))"
    }

    private func blankTitle() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M/d HH:mm"
        return "빈 화면 \(formatter.string(from: Date()))"
    }

    func persist() {
        if hasPDFDocument {
            stashVisiblePDFAnnotations()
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
                pdfPageIndex: pdfPageIndex,
                pdfNavigationMode: pdfNavigationMode,
                pdfSpreadMode: pdfSpreadMode,
                displayScalePercent: displayScalePercent
            )
        )
        saveCurrentDocumentToLibrary()
    }

    private func saveCurrentDocumentToLibrary() {
        guard let id = currentDocumentID,
              let folder = library.ensureDocumentFolder(id: id) else { return }

        let record = LibraryDocument(
            id: id,
            title: documentTitle,
            kind: documentKind,
            updatedAt: Date(),
            pdfPageIndex: pdfPageIndex,
            contentWidth: contentSize.width > 1 ? contentSize.width : nil,
            contentHeight: contentSize.height > 1 ? contentSize.height : nil,
            pdfNavigationMode: pdfNavigationMode,
            pdfSpreadMode: pdfSpreadMode,
            displayScalePercent: displayScalePercent
        )
        library.upsert(record)

        let drawingURL = folder.appendingPathComponent("drawing.drawing")
        try? drawing.dataRepresentation().write(to: drawingURL, options: .atomic)

        let shapesURL = folder.appendingPathComponent("shapes.json")
        if let data = try? JSONEncoder().encode(shapes) {
            try? data.write(to: shapesURL, options: .atomic)
        }

        let backgroundURL = folder.appendingPathComponent("background.jpg")
        if let image = backgroundImage,
           let data = image.jpegData(compressionQuality: 0.9) {
            try? data.write(to: backgroundURL, options: .atomic)
            library.saveThumbnail(image, for: id)
        } else {
            try? FileManager.default.removeItem(at: backgroundURL)
            library.saveThumbnail(nil, for: id)
        }

        let pdfURL = folder.appendingPathComponent("document.pdf")
        if let pdfData {
            try? pdfData.write(to: pdfURL, options: .atomic)
            savePageAnnotations(pageAnnotations, to: folder)
        } else {
            try? FileManager.default.removeItem(at: pdfURL)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("pdf-page-annotations.json"))
        }

        refreshLibrary()
    }

    private func savePageAnnotations(_ annotations: [Int: PDFPageAnnotation], to folder: URL) {
        var raw: [String: PDFPageAnnotation] = [:]
        for (index, value) in annotations {
            raw[String(index)] = value
        }
        let url = folder.appendingPathComponent("pdf-page-annotations.json")
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func loadPageAnnotations(from folder: URL) -> [Int: PDFPageAnnotation] {
        let url = folder.appendingPathComponent("pdf-page-annotations.json")
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: PDFPageAnnotation].self, from: data) else {
            return [:]
        }
        var result: [Int: PDFPageAnnotation] = [:]
        for (key, value) in raw {
            if let index = Int(key) {
                result[index] = value
            }
        }
        return result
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
