import CoreGraphics
import Foundation

/// C(뷰포트): A(콘텐츠)·B(필기) 위에서 보이는 창의 줌·오프셋.
struct CanvasViewport: Equatable {
    var zoomScale: CGFloat = 1
    var contentOffset: CGPoint = .zero
    /// 축소 후 A가 C보다 작을 때, 가운데 정렬용 뷰 좌표 여백.
    var centerInset: CGPoint = .zero
    /// DrawingCanvasView가 제스처와 싸우지 않도록, 값이 바뀔 때만 강제 적용한다.
    var applyToken: UInt = 0

    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 5

    mutating func zoomIn(factor: CGFloat = 1.25) {
        zoomScale = min(Self.maxZoom, zoomScale * factor)
        bumpApplyToken()
    }

    mutating func zoomOut(factor: CGFloat = 1.25) {
        zoomScale = max(Self.minZoom, zoomScale / factor)
        if zoomScale <= Self.minZoom + 0.01 {
            reset()
            return
        }
        bumpApplyToken()
    }

    mutating func reset() {
        zoomScale = 1
        contentOffset = .zero
        centerInset = .zero
        bumpApplyToken()
    }

    /// 콘텐츠가 화면에 맞도록 축소·확대한 뒤 가운데로 둔다.
    mutating func fitAndCenter(content: CGSize, in view: CGSize) {
        guard content.width > 1, content.height > 1, view.width > 1, view.height > 1 else {
            reset()
            return
        }
        let fit = min(view.width / content.width, view.height / content.height)
        zoomScale = min(Self.maxZoom, max(Self.minZoom, fit))
        refreshCenterInset(content: content, view: view)
        let scaled = CGSize(width: content.width * zoomScale, height: content.height * zoomScale)
        contentOffset = CGPoint(
            x: max(0, (scaled.width - view.width) / 2),
            y: max(0, (scaled.height - view.height) / 2)
        )
        bumpApplyToken()
    }

    mutating func refreshCenterInset(content: CGSize, view: CGSize) {
        guard content.width > 1, content.height > 1, view.width > 1, view.height > 1 else {
            centerInset = .zero
            return
        }
        let scaled = CGSize(width: content.width * zoomScale, height: content.height * zoomScale)
        centerInset = CGPoint(
            x: max(0, (view.width - scaled.width) / 2),
            y: max(0, (view.height - scaled.height) / 2)
        )
    }

    mutating func bumpApplyToken() {
        applyToken &+= 1
    }

    var percentLabel: String {
        "\(Int((zoomScale * 100).rounded()))%"
    }
}
