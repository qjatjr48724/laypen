import Foundation
import PencilKit

struct PDFPageAnnotation: Codable, Equatable {
    var drawingData: Data
    var shapes: [WhiteRectShape]
}

/// PDF 페이지별 필기·상자. 키는 페이지 인덱스 문자열.
final class PDFAnnotationStore {
    private let fileName = "pdf-page-annotations.json"

    func loadAll() -> [Int: PDFPageAnnotation] {
        guard let url = AppGroup.containerURL?.appendingPathComponent(fileName),
              let data = try? Data(contentsOf: url),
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

    func saveAll(_ annotations: [Int: PDFPageAnnotation]) {
        guard let url = AppGroup.containerURL?.appendingPathComponent(fileName) else { return }
        var raw: [String: PDFPageAnnotation] = [:]
        for (index, value) in annotations {
            raw[String(index)] = value
        }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func clear() {
        guard let url = AppGroup.containerURL?.appendingPathComponent(fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
