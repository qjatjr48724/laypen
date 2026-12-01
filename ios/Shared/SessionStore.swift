import Foundation
import UIKit

struct SessionMetadata: Codable, Equatable {
    var updatedAt: Date
    var hasBackgroundImage: Bool
    /// A(콘텐츠) 크기. 없으면 이미지·뷰 크기로 복원한다.
    var contentWidth: CGFloat? = nil
    var contentHeight: CGFloat? = nil
    var hasPDFDocument: Bool = false
    var pdfPageIndex: Int = 0
    var pdfNavigationMode: PDFNavigationMode = .continuous
    var pdfSpreadMode: PDFSpreadMode = .single
    var displayScalePercent: Int = CanvasViewport.defaultScalePercent
}

/// 현재 작업 세션 메타데이터 + 배경 이미지·PDF 로컬 보관.
final class SessionStore {
    private let backgroundFileName = "current-background.jpg"

    func saveBackground(_ image: UIImage) {
        guard let url = AppGroup.containerURL?.appendingPathComponent(backgroundFileName),
              let data = image.jpegData(compressionQuality: 0.92) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func loadBackground() -> UIImage? {
        guard let url = AppGroup.containerURL?.appendingPathComponent(backgroundFileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func clearBackground() {
        if let url = AppGroup.containerURL?.appendingPathComponent(backgroundFileName) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func savePDFData(_ data: Data) {
        guard let url = AppGroup.containerURL?.appendingPathComponent(AppGroup.currentPDFFileName) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func loadPDFData() -> Data? {
        guard let url = AppGroup.containerURL?.appendingPathComponent(AppGroup.currentPDFFileName),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    func clearPDFData() {
        if let url = AppGroup.containerURL?.appendingPathComponent(AppGroup.currentPDFFileName) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func saveMetadata(_ metadata: SessionMetadata) {
        guard let url = AppGroup.containerURL?.appendingPathComponent(AppGroup.sessionFileName),
              let data = try? JSONEncoder().encode(metadata) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func loadMetadata() -> SessionMetadata? {
        guard let url = AppGroup.containerURL?.appendingPathComponent(AppGroup.sessionFileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SessionMetadata.self, from: data)
    }
}
