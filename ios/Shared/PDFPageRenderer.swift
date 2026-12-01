import PDFKit
import UIKit

enum PDFPageRenderer {
    /// PDF 한 페이지를 포인트 크기 이미지로 렌더한다. contentSize(A) = 페이지 mediaBox 크기.
    static func image(from document: PDFDocument, pageIndex: Int) -> UIImage? {
        guard pageIndex >= 0, pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else { return nil }

        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: bounds.size))

            let cg = ctx.cgContext
            cg.saveGState()
            // PDFKit은 하단 원점. UIKit 상단 원점에 맞게 뒤집는다.
            cg.translateBy(x: 0, y: bounds.height)
            cg.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
    }
}
