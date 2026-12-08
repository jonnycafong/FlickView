import AppKit
import SwiftUI

/// 单页翻阅模式（对齐 Picture View 沉浸体验）：
/// - 全类型内容默认无遮挡铺满；
/// - 鼠标移近左右边缘时浮现半透明 ‹ / › 翻页按钮；
/// - 鼠标移近底部边缘时浮现悬浮信息与裁决条（键盘 S / ⌫ / R / Tab / ← / → / Esc 全程随时生效）。
struct FlickScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var viewer: ViewerModel
    @ObservedObject var browse: BrowserModel
    @State private var hoverZone = HoverZone()

    struct HoverZone: Equatable {
        var nearLeft = false
        var nearRight = false
        var nearBottom = false
    }

    var body: some View {
        ZStack {
            Color.fvWindow
            if viewer.queueCompleted {
                FolderCompletedView(browse: browse)
            } else if let file = viewer.currentFile {
                let kind = FileKind.of(file)
                let isMediaStage = (kind == .image || kind == .video) && !viewer.showRaw
                ZStack(alignment: .bottom) {
                    content(for: file, stage: isMediaStage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    if hoverZone.nearBottom {
                        footer(for: file)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 12)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeOut(duration: 0.16), value: hoverZone.nearBottom)

                navButtons
            }
            EdgeHintView(kind: viewer.edgeHint)
            UndoBanner(model: model, lifted: hoverZone.nearBottom)
        }
        .background(FlickPointerTracker(zone: $hoverZone))
        .onChange(of: browse.flickZoom) { applyZoom() }
        .onChange(of: viewer.currentFile) { applyZoom() }
    }

    // MARK: - 内容

    @ViewBuilder
    private func content(for file: URL, stage: Bool) -> some View {
        let kind = FileKind.of(file)
        if viewer.showRaw {
            RawTextView(file: file, caches: model.caches)
                .padding(.vertical, 20)
                .id(FlickIdentity(file: file, raw: true))
        } else if stage {
            // 图片与视频铺满暗底；视频不叠加 SwiftUI scaleEffect
            if kind == .video {
                model.registry.makeView(for: file)
                    .id(FlickIdentity(file: file, raw: false))
            } else {
                model.registry.makeView(for: file)
                    .scaleEffect(browse.flickZoom)
                    .id(FlickIdentity(file: file, raw: false))
            }
        } else if kind == .json || kind == .other || kind == .document {
            model.registry.makeView(for: file)
                .scaleEffect(browse.flickZoom)
                .padding(.horizontal, 36)
                .padding(.vertical, 20)
                .id(FlickIdentity(file: file, raw: false))
        } else {
            model.registry.makeView(for: file)
                .padding(.horizontal, 36)
                .padding(.vertical, 20)
                .id(FlickIdentity(file: file, raw: false))
        }
    }

    private func applyZoom() {
        guard let file = viewer.currentFile else { return }
        switch FileKind.of(file) {
        case .markdown, .html, .code:
            model.caches.web.instance(for: file)?.pageZoom = browse.flickZoom
        case .pdf:
            (model.registry.renderer(for: file) as? PDFRenderer)?.setZoom(browse.flickZoom, for: file)
        default:
            break
        }
    }

    private var navButtons: some View {
        HStack {
            NavButton(symbol: "chevron.left", visible: hoverZone.nearLeft) { viewer.go(-1) }
            Spacer()
            NavButton(symbol: "chevron.right", visible: hoverZone.nearRight) { viewer.go(+1) }
        }
        .padding(.horizontal, 12)
        .allowsHitTesting(hoverZone.nearLeft || hoverZone.nearRight)
    }

    // MARK: - 底部悬浮信息与裁决条（鼠标移近底部才显现）

    private func footer(for file: URL) -> some View {
        HStack(spacing: 10) {
            Badge(text: FileKind.badge(for: file))
            Text(file.lastPathComponent)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.fvLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            if model.verdict.keptOriginals.contains(file) {
                Text("★ 已保留").font(.system(size: 11)).foregroundStyle(.green)
            }
            if let note = browse.singleFileNote ?? model.accessNote {
                Text(note).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(1)
            }
            Spacer(minLength: 12)
            FooterAction(key: "Esc", label: "返回") { browse.exitFlick() }
            if [.markdown, .html, .json].contains(FileKind.of(file)) {
                FooterAction(key: "Tab", label: viewer.showRaw ? "渲染" : "源码") { viewer.toggleRaw() }
            }
            FooterAction(key: "S", label: "保留") { model.keepCurrent() }
            FooterAction(key: "⌫", label: "删除") { model.trashCurrent() }
            FooterAction(key: "R", label: "重命名") { model.renameCurrent() }
            Text(viewer.positionLabel)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.fvSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.fvSeparator.opacity(0.75), lineWidth: 0.8)
        )
        .frame(maxWidth: 920)
    }
}

/// 穿透式光标位置追踪（即使上方覆盖 WKWebView / PDFView / NSTextView 也能可靠感知边缘悬停，且不拦截任何点击）
private struct FlickPointerTracker: NSViewRepresentable {
    @Binding var zone: FlickScreen.HoverZone

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.onUpdate = { newZone in
            if zone != newZone {
                zone = newZone
            }
        }
        return view
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {
        nsView.onUpdate = { newZone in
            if zone != newZone {
                zone = newZone
            }
        }
    }

    static func dismantleNSView(_ nsView: TrackerView, coordinator: Void) {
        nsView.stop()
    }

    final class TrackerView: NSView {
        var onUpdate: ((FlickScreen.HoverZone) -> Void)?
        private var monitor: Any?
        private var current = FlickScreen.HoverZone()

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp, .mouseExited]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.evaluate(with: event)
                }
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func evaluate(with event: NSEvent) {
            guard let window, event.window === window || event.window == nil else {
                publish(FlickScreen.HoverZone())
                return
            }
            let winPoint = window.mouseLocationOutsideOfEventStream
            let pt = convert(winPoint, from: nil)
            guard bounds.width > 10, bounds.height > 10, bounds.contains(pt) else {
                publish(FlickScreen.HoverZone())
                return
            }
            let bottomTrigger: CGFloat = current.nearBottom ? 84 : 52
            let leftTrigger: CGFloat = current.nearLeft ? 88 : 64
            let rightTrigger: CGFloat = current.nearRight ? 88 : 64
            let next = FlickScreen.HoverZone(
                nearLeft: pt.x <= leftTrigger && pt.y < bounds.height - 64,
                nearRight: pt.x >= bounds.width - rightTrigger && pt.y < bounds.height - 64,
                nearBottom: pt.y >= bounds.height - bottomTrigger
            )
            publish(next)
        }

        private func publish(_ next: FlickScreen.HoverZone) {
            guard next != current else { return }
            current = next
            onUpdate?(next)
        }
    }
}

/// 每个文件 × 视图模式的稳定标识：换文件/切 Tab 时强制重建挂载点
private struct FlickIdentity: Hashable {
    let file: URL
    let raw: Bool
}

/// 左右悬停翻页按钮
private struct NavButton: View {
    let symbol: String
    let visible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 38, height: 60)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.38)))
                .contentShape(Rectangle())
        }
        .chromeButtonStyle()
        .opacity(visible ? 0.88 : 0)
        .allowsHitTesting(visible)
        .animation(.easeOut(duration: 0.14), value: visible)
    }
}

/// 底栏按键提示即按钮：点击与按键走同一动作
private struct FooterAction: View {
    let key: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            KeyHint(key, label: label)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.fvSeparator.opacity(hovering ? 0.8 : 0)))
        }
        .chromeButtonStyle()
        .onHover { hovering = $0 }
        .help("\(label)（\(key)）")
    }
}

/// 文件夹处理完（spec §3.4 文案）
private struct FolderCompletedView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 50, weight: .light))
                .foregroundStyle(.green.opacity(0.85))
            Text("这个文件夹已全部处理")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.fvLabel)
            Text("保留的在 Kept，删除的在废纸篓")
                .font(.system(size: 13))
                .foregroundStyle(.fvSecondary)
            HStack(spacing: 12) {
                Button("返回浏览") { browse.exitFlick() }
                if browse.browser != nil {
                    Button("下一个文件夹 ›") {
                        if !browse.nextFolder(+1) {
                            model.showNotice("已是最后一个文件夹")
                            browse.exitFlick()
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
    }
}

/// 删除后 4 秒内可撤销
private struct UndoBanner: View {
    @ObservedObject var model: AppModel
    var lifted: Bool = false

    var body: some View {
        VStack {
            Spacer()
            if let offer = model.undoOffer {
                HStack(spacing: 12) {
                    Text(offer).font(.system(size: 12.5)).foregroundStyle(.fvLabel)
                    Button("撤销") { model.undoTrash() }
                        .chromeButtonStyle()
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule().fill(.fvControl).shadow(color: .black.opacity(0.25), radius: 6, y: 2))
                .padding(.bottom, lifted ? 64 : 20)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.undoOffer)
        .animation(.easeOut(duration: 0.16), value: lifted)
    }
}
