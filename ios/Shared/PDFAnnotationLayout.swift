import CoreGraphics
import Foundation
import PencilKit

enum PDFAnnotationLayout {
    static func mergedDrawing(
        annotations: [Int: PDFPageAnnotation],
        frames: [PDFPageFrame]
    ) -> PKDrawing {
        var strokes: [PKStroke] = []
        for frame in frames {
            guard let data = annotations[frame.pageIndex]?.drawingData,
                  let drawing = try? PKDrawing(data: data) else { continue }
            let transform = CGAffineTransform(translationX: frame.rect.minX, y: frame.rect.minY)
            strokes.append(contentsOf: drawing.strokes.map { applying($0, transform) })
        }
        return PKDrawing(strokes: strokes)
    }

    static func mergedShapes(
        annotations: [Int: PDFPageAnnotation],
        frames: [PDFPageFrame]
    ) -> [WhiteRectShape] {
        var shapes: [WhiteRectShape] = []
        for frame in frames {
            guard let pageShapes = annotations[frame.pageIndex]?.shapes else { continue }
            for shape in pageShapes {
                var next = shape
                next.x += frame.rect.minX
                next.y += frame.rect.minY
                shapes.append(next)
            }
        }
        return shapes
    }

    static func splitDrawing(
        _ drawing: PKDrawing,
        frames: [PDFPageFrame]
    ) -> [Int: PKDrawing] {
        guard !frames.isEmpty else { return [:] }
        var buckets: [Int: [PKStroke]] = [:]
        for frame in frames {
            buckets[frame.pageIndex] = []
        }
        for stroke in drawing.strokes {
            let bounds = stroke.renderBounds
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let page = nearestPage(to: center, frames: frames)
            guard let frame = frames.first(where: { $0.pageIndex == page }) else { continue }
            let transform = CGAffineTransform(translationX: -frame.rect.minX, y: -frame.rect.minY)
            buckets[page, default: []].append(applying(stroke, transform))
        }
        var result: [Int: PKDrawing] = [:]
        for (page, strokes) in buckets {
            result[page] = PKDrawing(strokes: strokes)
        }
        return result
    }

    static func splitShapes(
        _ shapes: [WhiteRectShape],
        frames: [PDFPageFrame]
    ) -> [Int: [WhiteRectShape]] {
        guard !frames.isEmpty else { return [:] }
        var buckets: [Int: [WhiteRectShape]] = [:]
        for frame in frames {
            buckets[frame.pageIndex] = []
        }
        for shape in shapes {
            let center = CGPoint(x: shape.rect.midX, y: shape.rect.midY)
            let page = nearestPage(to: center, frames: frames)
            guard let frame = frames.first(where: { $0.pageIndex == page }) else { continue }
            var next = shape
            next.x -= frame.rect.minX
            next.y -= frame.rect.minY
            buckets[page, default: []].append(next)
        }
        return buckets
    }

    /// `PKStroke.transformed(using:)`는 없으므로 transform을 합성한다.
    private static func applying(_ stroke: PKStroke, _ transform: CGAffineTransform) -> PKStroke {
        PKStroke(
            ink: stroke.ink,
            path: stroke.path,
            transform: stroke.transform.concatenating(transform),
            mask: stroke.mask,
            randomSeed: stroke.randomSeed
        )
    }

    private static func nearestPage(to point: CGPoint, frames: [PDFPageFrame]) -> Int {
        if let hit = frames.first(where: { $0.rect.insetBy(dx: -8, dy: -8).contains(point) }) {
            return hit.pageIndex
        }
        var best = frames[0]
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for frame in frames {
            let dx = point.x - frame.rect.midX
            let dy = point.y - frame.rect.midY
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                best = frame
            }
        }
        return best.pageIndex
    }
}
