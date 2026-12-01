import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    private enum Destination {
        case home
        case canvas
    }

    @StateObject private var session = DrawingSessionModel()
    @AppStorage(AppColorThemeStore.key) private var colorThemeRaw = AppColorTheme.system.rawValue
    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var fileImporterToken = UUID()
    @State private var destination: Destination = .home
    @State private var showMacLink = false
    @State private var macPreferredName: String?
    @State private var macAutoConnect = false
    @State private var savedPeers: [LinkTrustStore.SavedPeer] = []

    private var colorTheme: Binding<AppColorTheme> {
        Binding(
            get: { AppColorTheme(rawValue: colorThemeRaw) ?? .system },
            set: { colorThemeRaw = $0.rawValue }
        )
    }

    var body: some View {
        Group {
            switch destination {
            case .home:
                HomeView(
                    colorTheme: colorTheme,
                    savedPeers: savedPeers,
                    recentDocuments: session.libraryDocuments,
                    onConnectSaved: { peer in
                        openMacLink(preferredName: peer.name, autoConnect: true)
                    },
                    onConnectOtherMac: {
                        openMacLink(preferredName: nil, autoConnect: false)
                    },
                    onBlankCanvas: {
                        session.startBlankCanvas()
                        destination = .canvas
                    },
                    onImportPhoto: { image in
                        session.startWithPhoto(image)
                        destination = .canvas
                    },
                    onImportFile: { url in
                        if session.startWithFileURL(url) {
                            destination = .canvas
                        }
                    },
                    onOpenDocument: { document in
                        if session.openLibraryDocument(document) {
                            destination = .canvas
                        }
                    },
                    onDeleteDocument: { document in
                        session.deleteLibraryDocument(document)
                    }
                )
            case .canvas:
                canvas
            }
        }
        .preferredColorScheme(colorTheme.wrappedValue.preferredColorScheme)
        .onAppear {
            let openedFromShare = session.bootstrap()
            refreshSavedPeers()
            session.refreshLibrary()
            if openedFromShare {
                destination = .canvas
            }
        }
        .onOpenURL { url in
            if session.consumePendingShareIfNeeded() {
                destination = .canvas
                return
            }
            if url.isFileURL, session.startWithFileURL(url) {
                destination = .canvas
            }
        }
        .fullScreenCover(isPresented: $showMacLink, onDismiss: {
            macPreferredName = nil
            macAutoConnect = false
            refreshSavedPeers()
        }) {
            MacLinkView(
                settings: $session.settings,
                preferredPeerName: macPreferredName,
                autoConnectTrusted: macAutoConnect
            )
        }
    }

    private var canvas: some View {
        ZStack {
            AnnotatedCanvas(
                drawing: $session.drawing,
                shapes: $session.shapes,
                selectedShapeID: $session.selectedShapeID,
                canUndo: $session.canUndo,
                canRedo: $session.canRedo,
                viewport: $session.viewport,
                contentSize: session.contentSize,
                tool: session.currentTool,
                isDrawingEnabled: session.settings.isDrawingEnabled,
                inputMode: session.settings.inputMode,
                isPlacingWhiteRect: session.isPlacingWhiteRect,
                backgroundImage: session.backgroundImage,
                onShapesChanged: { session.persist() },
                onWhiteRectPlacementFinished: { session.endWhiteRectPlacement() },
                onCanvasSizeChange: { session.noteCanvasSize($0) }
            )
            .ignoresSafeArea()

            VStack {
                HStack {
                    homeButton
                    Spacer()
                }
                Spacer()
            }
            .padding(.top, 12)
            .padding(.leading, 16)

            if session.isPlacingWhiteRect {
                VStack {
                    Text("드래그로 상자 크기 지정")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThickMaterial, in: Capsule())
                        .padding(.top, 56)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            if session.hasPDFDocument {
                VStack {
                    Spacer()
                    pdfPageChrome
                        .padding(.bottom, 18)
                }
                .allowsHitTesting(true)
            }

            EdgeSnappingDraggable { maxHeight in
                FloatingToolbar(
                    settings: $session.settings,
                    isMenuOpen: $session.isMenuOpen,
                    photoItem: $photoItem,
                    isPlacingWhiteRect: session.isPlacingWhiteRect,
                    isSavingPhoto: session.isSavingPhoto,
                    isPreparingShare: session.isPreparingShare,
                    canUndo: session.canUndo,
                    canRedo: session.canRedo,
                    onUndo: { session.undo() },
                    onRedo: { session.redo() },
                    onClearAll: { session.showClearConfirm = true },
                    onClearInk: { session.requestClearInk() },
                    onAddWhiteRect: { session.beginWhiteRectPlacement() },
                    onSavePhoto: {
                        Task { await session.saveAnnotatedPhoto() }
                    },
                    onExportShare: {
                        Task { await session.prepareShare() }
                    },
                    onPickPDF: { presentFileImporter() },
                    onConnectMac: {
                        openMacLink(preferredName: nil, autoConnect: false)
                    },
                    availableHeight: maxHeight
                )
            }
        }
        .background {
            FileImporterAnchor(
                isPresented: $showFileImporter,
                token: fileImporterToken,
                allowedContentTypes: [.pdf, .image],
                onPick: { url in
                    _ = session.startWithFileURL(url)
                }
            )
        }
        .onChange(of: session.viewport) { _, _ in
            session.updatePDFPageIndexFromViewport()
        }
        .onChange(of: session.drawing) { _, _ in
            session.persist()
        }
        .onChange(of: session.settings) { _, _ in
            session.persistSettings()
        }
        .onChange(of: photoItem) { _, newItem in
            Task {
                guard let newItem,
                      let data = try? await newItem.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                session.startWithPhoto(image)
                photoItem = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            session.persist()
        }
        .confirmationDialog("필기와 도형을 모두 삭제할까요?", isPresented: $session.showClearConfirm, titleVisibility: .visible) {
            Button("전체 삭제", role: .destructive) {
                session.clearAllConfirmed()
            }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog("필기만 삭제할까요? (상자는 유지)", isPresented: $session.showClearInkConfirm, titleVisibility: .visible) {
            Button("필기만 삭제", role: .destructive) {
                session.clearInkConfirmed()
            }
            Button("취소", role: .cancel) {}
        }
        .alert("알림", isPresented: Binding(
            get: { session.saveMessage != nil },
            set: { if !$0 { session.saveMessage = nil } }
        )) {
            Button("확인", role: .cancel) { session.saveMessage = nil }
        } message: {
            Text(session.saveMessage ?? "")
        }
        .laypenShareSheet(image: $session.shareImage)
    }

    private var homeButton: some View {
        Button {
            session.returnToHome()
            refreshSavedPeers()
            destination = .home
        } label: {
            Image(systemName: "house.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(.ultraThickMaterial, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("첫 화면")
    }

    private var pdfPageChrome: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if session.pdfNavigationMode == .paginated {
                    Button {
                        session.goToPreviousPDFPage()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                            .frame(width: 32, height: 32)
                    }
                    .disabled(session.pdfPageIndex <= 0)
                }

                Text(pdfPageLabel)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 72)

                if session.pdfNavigationMode == .paginated {
                    Button {
                        session.goToNextPDFPage()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.body.weight(.semibold))
                            .frame(width: 32, height: 32)
                    }
                    .disabled(!canGoNextPDFPage)
                }

                Divider()
                    .frame(height: 18)

                Menu {
                    ForEach(PDFNavigationMode.allCases) { mode in
                        Button {
                            session.setPDFNavigationMode(mode)
                        } label: {
                            Label(mode.title, systemImage: mode.systemImage)
                            if session.pdfNavigationMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    Label(session.pdfNavigationMode.title, systemImage: session.pdfNavigationMode.systemImage)
                        .labelStyle(.iconOnly)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("페이지 넘김 방식")
                .accessibilityValue(session.pdfNavigationMode.title)

                Menu {
                    ForEach(PDFSpreadMode.allCases) { mode in
                        Button {
                            session.setPDFSpreadMode(mode)
                        } label: {
                            Label(mode.title, systemImage: mode.systemImage)
                            if session.pdfSpreadMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    Label(session.pdfSpreadMode.title, systemImage: session.pdfSpreadMode.systemImage)
                        .labelStyle(.iconOnly)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("보기 방향")
                .accessibilityValue(session.pdfSpreadMode.title)
            }

            HStack(spacing: 10) {
                Image(systemName: "text.magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(session.displayScalePercent) },
                        set: { session.setDisplayScalePercent(Int($0.rounded())) }
                    ),
                    in: Double(CanvasViewport.minScalePercent)...Double(CanvasViewport.maxScalePercent),
                    step: 1
                )
                .frame(width: 160)
                Text("\(session.displayScalePercent)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(width: 44, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var pdfPageLabel: String {
        "\(session.pdfPageIndex + 1) / \(session.pdfPageCount)"
    }

    private var canGoNextPDFPage: Bool {
        let step = session.pdfSpreadMode == .twoPage ? 2 : 1
        return session.pdfPageIndex + step < session.pdfPageCount
    }

    private func openMacLink(preferredName: String?, autoConnect: Bool) {
        macPreferredName = preferredName
        macAutoConnect = autoConnect
        showMacLink = true
    }

    private func presentFileImporter() {
        FileImporterAnchor.present(isPresented: $showFileImporter, token: $fileImporterToken)
    }

    private func refreshSavedPeers() {
        savedPeers = LinkTrustStore.savedPeers()
    }
}
