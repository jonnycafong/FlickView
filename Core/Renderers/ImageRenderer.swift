import Combine
import SwiftUI

/// 图片渲染：原生视图，macOS 滚轮/触控板缩放、iOS 双指捏合/拖拽；ImageIO 降采样保证大图流畅
final class ImageRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .image, badge: "IMG", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(ImageCardView(file: file, caches: caches))
    }

    override func prepare(for file: URL) {
        caches.images.prepare(for: file)
    }
}

struct ImageCardView: View {
    @ObservedObject var entry: ImageEntry

    init(file: URL, caches: RenderCaches) {
        _entry = ObservedObject(wrappedValue: caches.images.entryOrCreate(for: file))
        caches.images.prepare(for: file)
    }

    var body: some View {
        ZStack {
            if entry.cgImage != nil {
                ImageHostView(entry: entry)
            } else {
                ProgressView {
                    Text("解码中…").foregroundStyle(.secondary)
                }
                .controlSize(.large)
            }
        }
    }
}

#if os(macOS)
struct ImageHostView: NSViewRepresentable {
    @ObservedObject var entry: ImageEntry

    func makeNSView(context: Context) -> ZoomPanImageView {
        let view = ZoomPanImageView(entry: entry)
        entry.attachedView = view
        return view
    }

    func updateNSView(_ nsView: ZoomPanImageView, context: Context) {}
}
#else
struct ImageHostView: UIViewRepresentable {
    @ObservedObject var entry: ImageEntry

    func makeUIView(context: Context) -> ZoomPanImageView {
        let view = ZoomPanImageView(entry: entry)
        entry.attachedView = view
        return view
    }

    func updateUIView(_ uiView: ZoomPanImageView, context: Context) {}
}
#endif

#if os(macOS)
/// macOS：滚轮缩放（鼠标滚轮 / ⌘+滚轮）、双指滚动平移、拖拽平移、双击放大/缩小窗口
final class ZoomPanImageView: NSView {
    let entry: ImageEntry
    private var bag = Set<AnyCancellable>()
    fileprivate var fitScale: CGFloat = 1
    /// 独立子图层承载图像，避免 AppKit 每次布局覆写 NSView 根图层的 frame/transform 导致拉伸变形
    fileprivate let imageLayer = CALayer()

    init(entry: ImageEntry) {
        self.entry = entry
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        imageLayer.contentsGravity = .resize
        layer?.addSublayer(imageLayer)
        entry.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshImage() }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        refreshImage()
    }

    override func scrollWheel(with event: NSEvent) {
        let isTrackpad = event.phase != [] || event.momentumPhase != []
        let command = event.modifierFlags.contains(.command)
        if isTrackpad && !command {
            // 双指滚动 → 平移
            entry.offset.width += event.scrollingDeltaX
            entry.offset.height += event.scrollingDeltaY
            entry.userAdjusted = true
            clampPan()
            applyTransform()
        } else {
            // 鼠标滚轮 / ⌘+滚轮 → 缩放（围绕光标）
            let location = convert(event.locationInWindow, from: nil)
            let factor = command
                ? pow(1.004, -event.scrollingDeltaY)
                : pow(1.0018, -event.deltaY)
            applyScale((entry.scale ?? fitScale) * factor, around: location)
        }
    }

    override func magnify(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        applyScale((entry.scale ?? fitScale) * (1 + event.magnification), around: location)
    }

    override func mouseDragged(with event: NSEvent) {
        entry.offset.width += event.deltaX
        entry.offset.height += event.deltaY
        entry.userAdjusted = true
        clampPan()
        applyTransform()
    }

    override func mouseDown(with event: NSEvent) {
        let clickCount = event.clickCount
        mouseDownScreenLocation = NSEvent.mouseLocation
        super.mouseDown(with: event)
        if clickCount == 2 {
            NotificationCenter.default.post(name: .flickviewToggleWindowSize, object: nil)
        }
    }

    /// 窗口尺寸切换后，让已写好的 scale / 复位立刻画出来。
    func adoptPictureScale() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // MARK: 1F-A 单击翻页（排除拖拽 >5px 与双击；双击改窗口尺寸）
    var onHalfScreenClick: ((String) -> Void)?
    private var mouseDownScreenLocation: NSPoint?

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard let onHalfScreenClick, let down = mouseDownScreenLocation else { return }
        mouseDownScreenLocation = nil
        guard event.clickCount == 1 else { return }  // 双击不算
        let up = NSEvent.mouseLocation
        let dx = up.x - down.x, dy = up.y - down.y
        guard dx * dx + dy * dy <= 25 else { return }  // 位移>5px = 拖拽不算
        let sidePoint = convert(up, from: nil)
        let side = sidePoint.x < bounds.midX ? "left" : "right"
        onHalfScreenClick(side)
    }

    // MARK: 自测辅助：程序化缩放并计时

    func zoomTest(steps: Int) -> [Double] {
        var timings: [Double] = []
        for _ in 0..<steps {
            let start = CFAbsoluteTimeGetCurrent()
            applyScale((entry.scale ?? fitScale) * 1.35, around: CGPoint(x: bounds.midX, y: bounds.midY))
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
            timings.append(elapsed)
        }
        return timings
    }
}
#else
/// iOS：双指捏合缩放、单指拖拽平移、双击复位
final class ZoomPanImageView: UIView {
    let entry: ImageEntry
    private var bag = Set<AnyCancellable>()
    fileprivate var fitScale: CGFloat = 1
    private var pinchStartScale: CGFloat = 1

    init(entry: ImageEntry) {
        self.entry = entry
        super.init(frame: .zero)
        layer.magnificationFilter = .linear
        isMultipleTouchEnabled = true
        entry.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshImage() }
            .store(in: &bag)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        // C1：单击 → chrome 显隐切换（照片 app 惯例）
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshImage()
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchStartScale = entry.scale ?? fitScale
        case .changed:
            applyScale(pinchStartScale * gesture.scale, around: gesture.location(in: self))
        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        entry.offset.width += translation.x
        entry.offset.height += translation.y
        entry.userAdjusted = true
        clampPan()
        applyTransform()
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        NotificationCenter.default.post(name: .flickviewChromeToggle, object: nil)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        // C2：双击切换缩放（适配 ↔ 2×，围绕点击点；照片 app 惯例）
        if entry.userAdjusted, (entry.scale ?? fitScale) > fitScale * 1.5 {
            resetToFit()
        } else {
            applyScale(fitScale * 2, around: gesture.location(in: self))
        }
    }
}
#endif

// MARK: - 双端共用的图像变换逻辑（NSView / UIView 的 bounds/layer 语义一致）

extension ZoomPanImageView {
    /// 统一的图像图层（macOS 用独立子图层避免与 NSView 根图层冲突；iOS 直接用 layer）
    fileprivate var contentLayer: CALayer? {
        #if os(macOS)
        return imageLayer
        #else
        return layer
        #endif
    }

    fileprivate func resetToFit() {
        entry.scale = nil
        entry.offset = .zero
        entry.userAdjusted = false
        refit()
    }

    fileprivate func refreshImage() {
        guard let cgImage = entry.cgImage else {
            contentLayer?.contents = nil
            return
        }
        if contentLayer?.contents == nil {
            contentLayer?.contents = cgImage
            contentLayer?.contentsGravity = .resize
        }
        if !entry.userAdjusted {
            refit()
        } else {
            applyTransform()
        }
    }

    fileprivate var imageSize: CGSize {
        guard let cgImage = entry.cgImage else { return .zero }
        return CGSize(width: cgImage.width, height: cgImage.height)
    }

    fileprivate func refit() {
        let size = imageSize
        guard size.width > 0, size.height > 0, bounds.width > 1, bounds.height > 1 else { return }
        // 严格按视口长宽比等比完整装入窗口，不裁切、不变形
        fitScale = min(bounds.width / size.width, bounds.height / size.height)
        if !entry.userAdjusted {
            // 未手动调整过：跟随窗口尺寸重新适配
            entry.scale = fitScale
            entry.offset = .zero
        } else if entry.scale == nil {
            entry.scale = fitScale
        }
        applyTransform()
    }

    fileprivate func applyTransform() {
        guard let cgImage = entry.cgImage, let targetLayer = contentLayer else { return }
        let scale = entry.scale ?? fitScale
        let base = CGSize(width: cgImage.width, height: cgImage.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        targetLayer.bounds = CGRect(origin: .zero, size: base)
        targetLayer.position = CGPoint(
            x: bounds.midX + entry.offset.width,
            y: bounds.midY + entry.offset.height
        )
        targetLayer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    /// 围绕锚点缩放到指定倍率（保持锚点下的图像点不动）
    fileprivate func applyScale(_ targetScale: CGFloat, around point: CGPoint) {
        guard entry.cgImage != nil else { return }
        let oldScale = entry.scale ?? fitScale
        let newScale = min(max(targetScale, fitScale * 0.1), fitScale * 40)
        guard newScale != oldScale, bounds.width > 1 else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        // offset' = (p-c)(1 - s'/s) + offset·(s'/s)
        let px = point.x - center.x
        let py = point.y - center.y
        let ratio = newScale / oldScale
        entry.offset.width = px * (1 - ratio) + entry.offset.width * ratio
        entry.offset.height = py * (1 - ratio) + entry.offset.height * ratio
        entry.scale = newScale
        entry.userAdjusted = true
        clampPan()
        applyTransform()
    }

    fileprivate func clampPan() {
        let size = imageSize
        guard size.width > 0 else { return }
        let scale = entry.scale ?? fitScale
        let halfW = size.width * scale / 2
        let halfH = size.height * scale / 2
        let maxX = max(halfW, bounds.width / 2) + 40
        let maxY = max(halfH, bounds.height / 2) + 40
        entry.offset.width = min(max(entry.offset.width, -maxX), maxX)
        entry.offset.height = min(max(entry.offset.height, -maxY), maxY)
    }
}
