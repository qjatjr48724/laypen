import UIKit
import UniformTypeIdentifiers
import SwiftUI
import PhotosUI
import PDFKit

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        loadSharedItem()
    }

    private func loadSharedItem() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = item.attachments?.first else {
            finish()
            return
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.pdf.identifier, options: nil) { [weak self] item, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let data = Self.pdfData(from: item) else {
                        self.finish()
                        return
                    }
                    ShareHandoff.savePendingPDF(data)
                    self.openHostAppOrPresentPDF(data)
                }
            }
            return
        }

        let imageType = UTType.image.identifier
        guard provider.hasItemConformingToTypeIdentifier(imageType) else {
            finish()
            return
        }

        provider.loadItem(forTypeIdentifier: imageType, options: nil) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let image = Self.image(from: item)
                if let image {
                    ShareHandoff.savePendingImage(image)
                    self.openHostAppOrPresentDrawing(with: image)
                } else {
                    self.finish()
                }
            }
        }
    }

    /// 가능하면 메인 Laypen 앱을 열고, 실패하면 확장 안에서 필기 UI를 연다.
    private func openHostAppOrPresentDrawing(with image: UIImage) {
        extensionContext?.open(ShareHandoff.importURL) { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    self.finish()
                } else {
                    self.presentDrawing(for: image)
                }
            }
        }
    }

    private func openHostAppOrPresentPDF(_ data: Data) {
        extensionContext?.open(ShareHandoff.importURL) { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    self.finish()
                } else {
                    self.presentPDF(data)
                }
            }
        }
    }

    private func presentDrawing(for image: UIImage) {
        let model = DrawingSessionModel()
        model.startWithPhoto(image, title: "공유 사진")
        let root = ShareDrawingView(model: model) { [weak self] in
            self?.finish()
        }
        embed(root)
    }

    private func presentPDF(_ data: Data) {
        let model = DrawingSessionModel()
        guard model.startWithPDFData(data) else {
            finish()
            return
        }
        let root = ShareDrawingView(model: model) { [weak self] in
            self?.finish()
        }
        embed(root)
    }

    private func embed<Content: View>(_ root: Content) {
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private static func image(from item: NSSecureCoding?) -> UIImage? {
        if let image = item as? UIImage {
            return image
        }
        if let url = item as? URL, let data = try? Data(contentsOf: url) {
            return UIImage(data: data)
        }
        if let data = item as? Data {
            return UIImage(data: data)
        }
        return nil
    }

    private static func pdfData(from item: NSSecureCoding?) -> Data? {
        if let data = item as? Data, PDFDocument(data: data) != nil {
            return data
        }
        if let url = item as? URL {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try? Data(contentsOf: url)
        }
        return nil
    }
}

private struct ShareDrawingView: View {
    @ObservedObject var model: DrawingSessionModel
    var onDone: () -> Void
    @State private var photoItem: PhotosPickerItem?
    @State private var showPDFImporter = false

    var body: some View {
        NavigationStack {
            ZStack {
                AnnotatedCanvas(
                    drawing: $model.drawing,
                    shapes: $model.shapes,
                    selectedShapeID: $model.selectedShapeID,
                    canUndo: $model.canUndo,
                    canRedo: $model.canRedo,
                    viewport: $model.viewport,
                    contentSize: model.contentSize,
                    tool: model.currentTool,
                    isDrawingEnabled: model.settings.isDrawingEnabled,
                    inputMode: model.settings.inputMode,
                    isPlacingWhiteRect: model.isPlacingWhiteRect,
                    backgroundImage: model.backgroundImage,
                    onShapesChanged: { model.persist() },
                    onWhiteRectPlacementFinished: { model.endWhiteRectPlacement() },
                    onCanvasSizeChange: { model.noteCanvasSize($0) }
                )
                .ignoresSafeArea(edges: .bottom)

                if model.hasPDFDocument {
                    VStack {
                        Spacer()
                        sharePDFChrome
                            .padding(.bottom, 12)
                    }
                }

                EdgeSnappingDraggable { maxHeight in
                    FloatingToolbar(
                        settings: $model.settings,
                        isMenuOpen: $model.isMenuOpen,
                        photoItem: $photoItem,
                        isPlacingWhiteRect: model.isPlacingWhiteRect,
                        isSavingPhoto: model.isSavingPhoto,
                        isPreparingShare: model.isPreparingShare,
                        canUndo: model.canUndo,
                        canRedo: model.canRedo,
                        onUndo: { model.undo() },
                        onRedo: { model.redo() },
                        onClearAll: { model.showClearConfirm = true },
                        onClearInk: { model.requestClearInk() },
                        onAddWhiteRect: { model.beginWhiteRectPlacement() },
                        onSavePhoto: {
                            Task { await model.saveAnnotatedPhoto() }
                        },
                        onExportShare: {
                            Task { await model.prepareShare() }
                        },
                        onPickPDF: { showPDFImporter = true },
                        availableHeight: maxHeight
                    )
                }
            }
            .navigationTitle("Laypen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기", action: onDone)
                }
            }
            .onChange(of: photoItem) { _, newItem in
                Task {
                    guard let newItem,
                          let data = try? await newItem.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    model.startWithPhoto(image)
                    photoItem = nil
                }
            }
            .fileImporter(
                isPresented: $showPDFImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                _ = model.startWithPDFURL(url)
            }
            .confirmationDialog("필기와 도형을 모두 삭제할까요?", isPresented: $model.showClearConfirm, titleVisibility: .visible) {
                Button("전체 삭제", role: .destructive) { model.clearAllConfirmed() }
                Button("취소", role: .cancel) {}
            }
            .confirmationDialog("필기만 삭제할까요? (상자는 유지)", isPresented: $model.showClearInkConfirm, titleVisibility: .visible) {
                Button("필기만 삭제", role: .destructive) { model.clearInkConfirmed() }
                Button("취소", role: .cancel) {}
            }
            .alert("알림", isPresented: Binding(
                get: { model.saveMessage != nil },
                set: { if !$0 { model.saveMessage = nil } }
            )) {
                Button("확인", role: .cancel) { model.saveMessage = nil }
            } message: {
                Text(model.saveMessage ?? "")
            }
            .laypenShareSheet(image: $model.shareImage)
        }
    }

    private var sharePDFChrome: some View {
        HStack(spacing: 10) {
            if model.pdfNavigationMode == .paginated {
                Button {
                    model.goToPreviousPDFPage()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 32, height: 32)
                }
                .disabled(model.pdfPageIndex <= 0)

                Text(sharePDFPageLabel)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 64)

                Button {
                    model.goToNextPDFPage()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 32, height: 32)
                }
                .disabled(!shareCanGoNext)

                Divider().frame(height: 18)
            } else {
                Text(sharePDFPageLabel)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 64)

                Divider().frame(height: 18)
            }

            Menu {
                ForEach(PDFNavigationMode.allCases) { mode in
                    Button {
                        model.setPDFNavigationMode(mode)
                    } label: {
                        Label(mode.title, systemImage: mode.systemImage)
                    }
                }
            } label: {
                Image(systemName: model.pdfNavigationMode.systemImage)
                    .frame(width: 32, height: 32)
            }

            Menu {
                ForEach(PDFSpreadMode.allCases) { mode in
                    Button {
                        model.setPDFSpreadMode(mode)
                    } label: {
                        Label(mode.title, systemImage: mode.systemImage)
                    }
                }
            } label: {
                Image(systemName: model.pdfSpreadMode.systemImage)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial, in: Capsule())
    }

    private var sharePDFPageLabel: String {
        if model.pdfNavigationMode == .continuous {
            return "\(model.pdfPageCount)쪽"
        }
        if model.pdfSpreadMode == .twoPage,
           model.pdfPageIndex + 1 < model.pdfPageCount {
            return "\(model.pdfPageIndex + 1)-\(model.pdfPageIndex + 2) / \(model.pdfPageCount)"
        }
        return "\(model.pdfPageIndex + 1) / \(model.pdfPageCount)"
    }

    private var shareCanGoNext: Bool {
        let step = model.pdfSpreadMode == .twoPage ? 2 : 1
        return model.pdfPageIndex + step < model.pdfPageCount
    }
}
