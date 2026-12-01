import PDFKit
import UIKit

struct PDFPageFrame: Equatable {
    var pageIndex: Int
    var rect: CGRect
}

enum PDFPageRenderer {
    static let pageGap: CGFloat = 16

    /// PDF 한 페이지를 포인트 크기 이미지로 렌더한다. contentSize(A) = 페이지 mediaBox 크기.
    static func image(from document: PDFDocument, pageIndex: Int, scale: CGFloat = UIScreen.main.scale) -> UIImage? {
        guard pageIndex >= 0, pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else { return nil }

        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = max(1, scale)
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: bounds.size))

            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: bounds.height)
            cg.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
    }

    static func pageSize(from document: PDFDocument, pageIndex: Int) -> CGSize? {
        guard pageIndex >= 0, pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        return bounds.size
    }

    /// 네비게이션·양면 설정에 따라 화면에 깔 페이지 프레임을 만든다.
    static func layout(
        document: PDFDocument,
        navigation: PDFNavigationMode,
        spread: PDFSpreadMode,
        focusPage: Int
    ) -> (size: CGSize, frames: [PDFPageFrame]) {
        let count = document.pageCount
        guard count > 0 else { return (.zero, []) }

        switch navigation {
        case .paginated:
            let start = min(max(focusPage, 0), count - 1)
            var indices = [start]
            if spread == .twoPage, start + 1 < count {
                indices.append(start + 1)
            }
            return horizontalRow(document: document, pageIndices: indices)

        case .continuous:
            if spread == .single {
                return verticalStack(document: document, pageIndices: Array(0..<count))
            }
            return continuousTwoPage(document: document)
        }
    }

    static func compositeImage(
        document: PDFDocument,
        frames: [PDFPageFrame],
        canvasSize: CGSize,
        scale: CGFloat
    ) -> UIImage? {
        guard canvasSize.width > 1, canvasSize.height > 1, !frames.isEmpty else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = max(1, scale)
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { ctx in
            UIColor(white: 0.92, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))

            for frame in frames {
                guard let page = document.page(at: frame.pageIndex) else { continue }
                UIColor.white.setFill()
                ctx.fill(frame.rect)

                let cg = ctx.cgContext
                cg.saveGState()
                cg.translateBy(x: frame.rect.minX, y: frame.rect.maxY)
                cg.scaleBy(x: 1, y: -1)
                let bounds = page.bounds(for: .mediaBox)
                let sx = frame.rect.width / max(bounds.width, 1)
                let sy = frame.rect.height / max(bounds.height, 1)
                cg.scaleBy(x: sx, y: sy)
                page.draw(with: .mediaBox, to: cg)
                cg.restoreGState()
            }
        }
    }

    private static func horizontalRow(
        document: PDFDocument,
        pageIndices: [Int]
    ) -> (size: CGSize, frames: [PDFPageFrame]) {
        var frames: [PDFPageFrame] = []
        var x: CGFloat = 0
        var height: CGFloat = 0
        for (i, index) in pageIndices.enumerated() {
            guard let size = pageSize(from: document, pageIndex: index) else { continue }
            if i > 0 { x += pageGap }
            frames.append(PDFPageFrame(pageIndex: index, rect: CGRect(origin: CGPoint(x: x, y: 0), size: size)))
            x += size.width
            height = max(height, size.height)
        }
        frames = frames.map { frame in
            var next = frame
            next.rect.origin.y = max(0, (height - frame.rect.height) / 2)
            return next
        }
        return (CGSize(width: max(x, 1), height: max(height, 1)), frames)
    }

    private static func verticalStack(
        document: PDFDocument,
        pageIndices: [Int]
    ) -> (size: CGSize, frames: [PDFPageFrame]) {
        var frames: [PDFPageFrame] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        for (i, index) in pageIndices.enumerated() {
            guard let size = pageSize(from: document, pageIndex: index) else { continue }
            if i > 0 { y += pageGap }
            frames.append(PDFPageFrame(pageIndex: index, rect: CGRect(origin: CGPoint(x: 0, y: y), size: size)))
            y += size.height
            width = max(width, size.width)
        }
        frames = frames.map { frame in
            var next = frame
            next.rect.origin.x = max(0, (width - frame.rect.width) / 2)
            return next
        }
        return (CGSize(width: max(width, 1), height: max(y, 1)), frames)
    }

    private static func continuousTwoPage(
        document: PDFDocument
    ) -> (size: CGSize, frames: [PDFPageFrame]) {
        let count = document.pageCount
        var frames: [PDFPageFrame] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var index = 0
        var row = 0

        while index < count {
            if row > 0 { y += pageGap }

            guard let leftSize = pageSize(from: document, pageIndex: index) else {
                index += 1
                continue
            }

            var rowFrames: [PDFPageFrame] = [
                PDFPageFrame(pageIndex: index, rect: CGRect(origin: CGPoint(x: 0, y: y), size: leftSize))
            ]
            var rowHeight = leftSize.height
            var rowWidth = leftSize.width

            if index + 1 < count, let rightSize = pageSize(from: document, pageIndex: index + 1) {
                let rightX = leftSize.width + pageGap
                rowFrames.append(
                    PDFPageFrame(
                        pageIndex: index + 1,
                        rect: CGRect(origin: CGPoint(x: rightX, y: y), size: rightSize)
                    )
                )
                rowHeight = max(rowHeight, rightSize.height)
                rowWidth = rightX + rightSize.width
                index += 2
            } else {
                index += 1
            }

            for i in rowFrames.indices {
                rowFrames[i].rect.origin.y = y + max(0, (rowHeight - rowFrames[i].rect.height) / 2)
            }
            frames.append(contentsOf: rowFrames)
            y += rowHeight
            width = max(width, rowWidth)
            row += 1
        }

        return (CGSize(width: max(width, 1), height: max(y, 1)), frames)
    }
}
