import Foundation

/// PDF를 페이지 단위로 넘길지, 이어서 스크롤할지.
enum PDFNavigationMode: String, Codable, CaseIterable, Identifiable {
    case paginated
    case continuous

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paginated: return "페이지 넘김"
        case .continuous: return "스크롤"
        }
    }

    var systemImage: String {
        switch self {
        case .paginated: return "doc.plaintext"
        case .continuous: return "arrow.up.arrow.down"
        }
    }
}

/// PDF를 한 장씩 볼지, 두 장씩 볼지.
enum PDFSpreadMode: String, Codable, CaseIterable, Identifiable {
    case single
    case twoPage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: return "한쪽으로 보기"
        case .twoPage: return "양쪽으로 보기"
        }
    }

    var systemImage: String {
        switch self {
        case .single: return "rectangle"
        case .twoPage: return "rectangle.split.2x1"
        }
    }
}
