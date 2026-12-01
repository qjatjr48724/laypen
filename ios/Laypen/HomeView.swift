import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 앱을 켰을 때 가운데에 선택지만 두는 첫 화면.
struct HomeView: View {
    @Binding var colorTheme: AppColorTheme
    var savedPeers: [LinkTrustStore.SavedPeer]
    var recentDocuments: [LibraryDocument]
    var onConnectSaved: (LinkTrustStore.SavedPeer) -> Void
    var onConnectOtherMac: () -> Void
    var onBlankCanvas: () -> Void
    var onImportPhoto: (UIImage) -> Void
    var onImportFile: (URL) -> Void
    var onOpenDocument: (LibraryDocument) -> Void
    var onDeleteDocument: (LibraryDocument) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    /// fileImporter를 닫았다가 다시 열 때 시트 재부착용.
    @State private var fileImporterToken = UUID()

    var body: some View {
        ZStack {
            background
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 8) {
                        Text("Laypen")
                            .font(.system(size: 42, weight: .semibold, design: .serif))
                            .foregroundStyle(.primary)
                        Text("무엇을 할까요?")
                            .font(.system(.body, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 24)

                    VStack(spacing: 10) {
                        if savedPeers.isEmpty {
                            homeButton(
                                title: "맥에 연결",
                                subtitle: "근처 맥을 찾아 필기·조작합니다",
                                systemImage: "laptopcomputer",
                                style: .regular,
                                action: onConnectOtherMac
                            )
                        } else {
                            ForEach(savedPeers) { peer in
                                homeButton(
                                    title: "\(peer.name)에 연결",
                                    subtitle: "저장해 둔 맥으로 바로 붙습니다",
                                    systemImage: "laptopcomputer",
                                    style: .savedPeer,
                                    badge: "저장됨",
                                    action: { onConnectSaved(peer) }
                                )
                            }
                            homeButton(
                                title: "다른 맥에 연결",
                                subtitle: "목록에서 새 맥을 고릅니다",
                                systemImage: "laptopcomputer.and.iphone",
                                style: .regular,
                                action: onConnectOtherMac
                            )
                        }

                        homeButton(
                            title: "빈 화면에서 필기",
                            subtitle: "흰 캔버스를 엽니다",
                            systemImage: "square.and.pencil",
                            style: .regular,
                            action: onBlankCanvas
                        )

                        PhotosPicker(selection: $photoItem, matching: .images) {
                            homeLabel(
                                title: "사진 불러오기",
                                subtitle: "사진 앱에서 골라 필기합니다",
                                systemImage: "photo",
                                style: .regular
                            )
                        }
                        .buttonStyle(.plain)

                        homeButton(
                            title: "파일 불러오기",
                            subtitle: "파일 앱에서 PDF·이미지를 엽니다",
                            systemImage: "folder",
                            style: .regular,
                            action: presentFileImporter
                        )
                    }
                    .frame(maxWidth: 380)

                    if !recentDocuments.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("최근 파일")
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            ForEach(recentDocuments) { document in
                                recentRow(document)
                            }
                        }
                        .frame(maxWidth: 380)
                        .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }

            VStack {
                HStack {
                    Spacer()
                    themeMenu
                }
                Spacer()
            }
            .padding(.top, 12)
            .padding(.trailing, 16)
        }
        .background {
            FileImporterAnchor(
                isPresented: $showFileImporter,
                token: fileImporterToken,
                allowedContentTypes: [.pdf, .image],
                onPick: onImportFile
            )
        }
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                defer { photoItem = nil }
                guard let data = try? await newItem.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                onImportPhoto(image)
            }
        }
    }

    private func presentFileImporter() {
        FileImporterAnchor.present(isPresented: $showFileImporter, token: $fileImporterToken)
    }

    private func recentRow(_ document: LibraryDocument) -> some View {
        HStack(spacing: 8) {
            Button {
                onOpenDocument(document)
            } label: {
                HStack(spacing: 12) {
                    recentThumbnail(document)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(document.title)
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(document.subtitle) · \(relativeDate(document.updatedAt))")
                            .font(.system(.caption, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                onDeleteDocument(document)
            } label: {
                Image(systemName: "trash")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.red.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("삭제")
            .padding(.trailing, 6)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 1)
        )
        .contextMenu {
            Button(role: .destructive) {
                onDeleteDocument(document)
            } label: {
                Label("삭제", systemImage: "trash")
            }
        }
    }

    private func recentThumbnail(_ document: LibraryDocument) -> some View {
        Group {
            if let image = DocumentLibrary.shared.thumbnail(for: document.id) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: document.systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 44, height: 44)
        .background(Color.accentColor.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private var background: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color(.systemBackground), Color(.secondarySystemBackground)]
                : [Color(.systemGroupedBackground), Color(.systemBackground)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var themeMenu: some View {
        Menu {
            ForEach(AppColorTheme.allCases) { theme in
                Button {
                    colorTheme = theme
                } label: {
                    Label(theme.title, systemImage: theme.systemImage)
                    if colorTheme == theme {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            Image(systemName: colorTheme.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
        }
        .accessibilityLabel("화면 테마")
        .accessibilityValue(colorTheme.title)
    }

    private enum HomeActionStyle {
        case savedPeer
        case regular
    }

    private func homeButton(
        title: String,
        subtitle: String,
        systemImage: String,
        style: HomeActionStyle,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            homeLabel(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                style: style,
                badge: badge
            )
        }
        .buttonStyle(.plain)
    }

    private func homeLabel(
        title: String,
        subtitle: String,
        systemImage: String,
        style: HomeActionStyle,
        badge: String? = nil
    ) -> some View {
        let isSaved = style == .savedPeer
        return HStack(alignment: .center, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: isSaved ? 22 : 20, weight: .semibold))
                .foregroundStyle(isSaved ? Color.white : Color.accentColor)
                .frame(width: 40, height: 40)
                .background {
                    if isSaved {
                        Circle().fill(Color.accentColor)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(isSaved ? .title3 : .body, design: .rounded).weight(.semibold))
                        .foregroundStyle(.primary)
                    if let badge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }
                Text(subtitle)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSaved ? Color.accentColor : Color.secondary.opacity(0.55))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isSaved ? 18 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    isSaved
                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
                        : Color(.secondarySystemGroupedBackground)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSaved
                        ? Color.accentColor.opacity(0.45)
                        : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06),
                    lineWidth: isSaved ? 1.5 : 1
                )
        )
    }
}
