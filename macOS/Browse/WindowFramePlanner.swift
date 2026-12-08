import CoreGraphics
import Foundation
import ImageIO

/// Picture View 的窗口尺寸：整图自适应、按像素 100%、200%，以及铺满屏幕。
/// 双击在前三档之间循环，窗口跟着放大或缩小。
enum WindowFramePlanner {
    enum Step: Equatable {
        /// 整张图放进窗口，窗口按画面比例尽量铺满屏幕。
        case fit
        /// 按像素 1:1，窗口收到图片尺寸（超出屏幕则裁到屏幕内）。
        case actual
        /// 按像素 2:1，窗口再放大一档。
        case doubled
        /// 窗口铺满可见屏幕，图片重新适配进窗口。
        case screen
    }

    static let minimum = CGSize(width: 720, height: 520)
    static let matchTolerance: CGFloat = 36

    static func frame(step: Step, pixelSize: CGSize?, visible: CGRect) -> CGRect {
        switch step {
        case .fit:
            return fitted(aspect: aspect(of: pixelSize), visible: visible)
        case .actual:
            return pixelFrame(pixelSize: pixelSize, factor: 1, visible: visible)
        case .doubled:
            return pixelFrame(pixelSize: pixelSize, factor: 2, visible: visible)
        case .screen:
            return visible.integral
        }
    }

    /// 双击的下一档。未手动缩放时先放到 100%；100% 再放到 200%；再双击回到整图。
    static func nextStep(
        current: CGRect,
        pixelSize: CGSize?,
        visible: CGRect,
        userAdjusted: Bool,
        scale: CGFloat?
    ) -> Step {
        guard pixelSize != nil else {
            let fit = frame(step: .fit, pixelSize: nil, visible: visible)
            return matches(current, fit) ? .screen : .fit
        }
        if !userAdjusted { return .actual }
        if (scale ?? 1) < 1.5 { return .doubled }
        return .fit
    }

    static func matches(_ frame: CGRect, _ target: CGRect, tolerance: CGFloat = matchTolerance) -> Bool {
        abs(frame.width - target.width) <= tolerance && abs(frame.height - target.height) <= tolerance
    }

    /// 只读文件头里的像素尺寸，不解码。方向 5–8 时宽高对调。
    static func pixelSize(of url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        func number(_ key: CFString) -> CGFloat? {
            if let value = props[key] as? CGFloat { return value }
            if let value = props[key] as? Double { return CGFloat(value) }
            if let value = props[key] as? Int { return CGFloat(value) }
            return nil
        }
        guard let width = number(kCGImagePropertyPixelWidth),
              let height = number(kCGImagePropertyPixelHeight),
              width > 1, height > 1 else { return nil }
        let orientation = Int(number(kCGImagePropertyOrientation) ?? 1)
        if (5...8).contains(orientation) {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }

    private static func aspect(of pixelSize: CGSize?) -> CGFloat {
        guard let pixelSize, pixelSize.width > 1, pixelSize.height > 1 else { return 4.0 / 3.0 }
        return min(max(pixelSize.width / pixelSize.height, 0.25), 4)
    }

    private static func fitted(aspect: CGFloat, visible: CGRect) -> CGRect {
        var width = visible.width
        var height = width / aspect
        if height > visible.height {
            height = visible.height
            width = height * aspect
        }
        return centered(width: width, height: height, visible: visible)
    }

    private static func pixelFrame(pixelSize: CGSize?, factor: CGFloat, visible: CGRect) -> CGRect {
        guard let pixelSize, pixelSize.width > 1, pixelSize.height > 1 else {
            return visible.integral
        }
        var width = pixelSize.width * factor
        var height = pixelSize.height * factor
        if width > visible.width || height > visible.height {
            let scale = min(visible.width / width, visible.height / height)
            width *= scale
            height *= scale
        }
        return centered(width: width, height: height, visible: visible)
    }

    private static func centered(width: CGFloat, height: CGFloat, visible: CGRect) -> CGRect {
        let width = min(max(width, minimum.width), visible.width)
        let height = min(max(height, minimum.height), visible.height)
        return CGRect(
            x: visible.midX - width / 2,
            y: visible.midY - height / 2,
            width: width,
            height: height
        ).integral
    }
}
