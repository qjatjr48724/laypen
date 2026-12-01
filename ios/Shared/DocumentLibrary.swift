import Foundation
import UIKit

enum LibraryDocumentKind: String, Codable, Equatable {
    case photo
    case pdf
    case blank
}

struct LibraryDocument: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var kind: LibraryDocumentKind
    var updatedAt: Date
    var pdfPageIndex: Int
    var contentWidth: CGFloat?
    var contentHeight: CGFloat?
    var pdfNavigationMode: PDFNavigationMode = .continuous
    var pdfSpreadMode: PDFSpreadMode = .single
    var displayScalePercent: Int = CanvasViewport.defaultScalePercent

    var subtitle: String {
        switch kind {
        case .photo: return "사진"
        case .pdf: return "PDF"
        case .blank: return "빈 화면"
        }
    }

    var systemImage: String {
        switch kind {
        case .photo: return "photo"
        case .pdf: return "doc.richtext"
        case .blank: return "square.and.pencil"
        }
    }
}

/// 열어 둔 문서(사진/PDF/빈 화면)를 기기에 보관하고 첫 화면에서 다시 연다.
final class DocumentLibrary {
    static let shared = DocumentLibrary()

    private let indexFileName = "library-index.json"
    private let folderName = "documents"

    private var rootURL: URL? {
        AppGroup.containerURL?.appendingPathComponent(folderName, isDirectory: true)
    }

    func list() -> [LibraryDocument] {
        loadIndex().sorted { $0.updatedAt > $1.updatedAt }
    }

    func documentURL(for id: UUID) -> URL? {
        rootURL?.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func ensureDocumentFolder(id: UUID) -> URL? {
        guard let url = documentURL(for: id) else { return nil }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func upsert(_ document: LibraryDocument) {
        var index = loadIndex()
        if let i = index.firstIndex(where: { $0.id == document.id }) {
            index[i] = document
        } else {
            index.insert(document, at: 0)
        }
        // 최근 40개만 유지
        if index.count > 40 {
            let removed = index.suffix(from: 40)
            index = Array(index.prefix(40))
            for item in removed {
                deleteFiles(for: item.id)
            }
        }
        saveIndex(index)
    }

    func remove(id: UUID) {
        var index = loadIndex()
        index.removeAll { $0.id == id }
        saveIndex(index)
        deleteFiles(for: id)
    }

    func thumbnail(for id: UUID) -> UIImage? {
        guard let url = documentURL(for: id)?.appendingPathComponent("thumbnail.jpg"),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func saveThumbnail(_ image: UIImage?, for id: UUID) {
        guard let folder = ensureDocumentFolder(id: id) else { return }
        let url = folder.appendingPathComponent("thumbnail.jpg")
        guard let image,
              let data = image.jpegData(compressionQuality: 0.72) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private func deleteFiles(for id: UUID) {
        guard let url = documentURL(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func loadIndex() -> [LibraryDocument] {
        guard let root = rootURL else { return [] }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(indexFileName)
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([LibraryDocument].self, from: data) else {
            return []
        }
        return list
    }

    private func saveIndex(_ documents: [LibraryDocument]) {
        guard let root = rootURL else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(indexFileName)
        guard let data = try? JSONEncoder().encode(documents) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
