import CoreGraphics
import Foundation

/// C(뷰포트): A(콘텐츠)·B(필기) 위에서 보이는 창의 줌·오프셋.
///
/// 가운데 정렬은 UIScrollView처럼 `contentInset` + (보통 음수) `contentOffset`으로 맞춘다.
/// SwiftUI 레이어는 `-contentOffset`만 쓰면 캔버스와 같은 위치에 온다.
struct CanvasViewport: Equatable {
    var zoomScale: CGFloat = 1
    var contentOffset: CGPoint = .zero
    /// DrawingCanvasView가 제스처와 싸우지 않도록, 값이 바뀔 때만 강제 적용한다.
    var applyToken: UInt = 0

    static let minZoom: CGFloat = 0.01
    static let maxZoom: CGFloat = 2
    static let minScalePercent = 1
    static let maxScalePercent = 200
    static let defaultScalePercent = 100

    mutating func reset() {
        zoomScale = CGFloat(Self.defaultScalePercent) / 100
        contentOffset = .zero
        bumpApplyToken()
    }

    /// 화면 비율(1…200%)을 적용하고 가운데로 둔다. 100% = 콘텐츠 1x.
    mutating func applyDisplayPercent(_ percent: Int, content: CGSize, in view: CGSize) {
        let clamped = min(Self.maxScalePercent, max(Self.minScalePercent, percent))
        zoomScale = min(Self.maxZoom, max(Self.minZoom, CGFloat(clamped) / 100))
        center(content: content, in: view)
        bumpApplyToken()
    }

    /// 현재 zoom 기준으로 콘텐츠를 화면 가운데에 두는 contentOffset을 계산한다.
    mutating func center(content: CGSize, in view: CGSize) {
        guard content.width > 1, content.height > 1, view.width > 1, view.height > 1 else {
            contentOffset = .zero
            return
        }
        let scaled = CGSize(width: content.width * zoomScale, height: content.height * zoomScale)
        let insetX = max(0, (view.width - scaled.width) / 2)
        let insetY = max(0, (view.height - scaled.height) / 2)
        // UIScrollView 관례: 작을 때는 -inset, 클 때는 중앙 스크롤 오프셋.
        if scaled.width <= view.width + 0.5 {
            contentOffset.x = -insetX
        } else {
            contentOffset.x = (scaled.width - view.width) / 2
        }
        if scaled.height <= view.height + 0.5 {
            contentOffset.y = -insetY
        } else {
            contentOffset.y = (scaled.height - view.height) / 2
        }
    }

    mutating func bumpApplyToken() {
        applyToken &+= 1
    }

    var percentLabel: String {
        "\(Int((zoomScale * 100).rounded()))%"
    }

    var displayPercent: Int {
        Int((zoomScale * 100).rounded())
    }
}
