import SwiftUI
import UniformTypeIdentifiers

/// SwiftUI `fileImporter`가 취소 후 다시 안 뜨는 경우를 피하기 위한 앵커.
/// 본문 뷰를 remount하지 않고, 숨은 뷰만 토큰으로 다시 붙인다.
struct FileImporterAnchor: View {
    @Binding var isPresented: Bool
    var token: UUID
    var allowedContentTypes: [UTType]
    var onPick: (URL) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .id(token)
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: allowedContentTypes,
                allowsMultipleSelection: false
            ) { result in
                isPresented = false
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    onPick(url)
                case .failure:
                    break
                }
            }
    }

    /// 이미 열려 있으면 닫은 뒤 토큰을 바꿔 다시 연다.
    static func present(isPresented: Binding<Bool>, token: Binding<UUID>) {
        if isPresented.wrappedValue {
            isPresented.wrappedValue = false
            token.wrappedValue = UUID()
            DispatchQueue.main.async {
                isPresented.wrappedValue = true
            }
            return
        }
        token.wrappedValue = UUID()
        DispatchQueue.main.async {
            isPresented.wrappedValue = true
        }
    }
}
