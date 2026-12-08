import AppKit
import SwiftUI

/// 顶栏控件岛：继承 NSControl 以阻止 NSTitlebarView 将控件间隙的点击劫持为拖窗（供自测 C38 与顶栏分组使用）
final class InteractionIslandView: NSControl {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
}

struct InteractionIsland: NSViewRepresentable {
    func makeNSView(context: Context) -> InteractionIslandView { InteractionIslandView() }
    func updateNSView(_ nsView: InteractionIslandView, context: Context) {}
}

/// 顶栏空白处：继承 NSControl 接管标题栏点击，仅在拖拽超过阈值后才发起窗口移动，彻底消除轻点漂移
final class WindowDragRegionView: NSControl {
    static let dragThreshold: CGFloat = 4

    private var downEvent: NSEvent?
    private var didDrag = false

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downEvent = event
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let start = downEvent else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard hypot(dx, dy) >= Self.dragThreshold else { return }
        didDrag = true
        downEvent = nil
        window?.performDrag(with: start)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = didDrag
        downEvent = nil
        didDrag = false
        if !wasDrag, event.clickCount == 2 {
            window?.zoom(nil)
        }
    }
}

/// 空白拖窗条（路径右侧留白等）
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragRegionView { WindowDragRegionView() }
    func updateNSView(_ nsView: WindowDragRegionView, context: Context) {}
}

// MARK: - 原生 NSButton 顶栏控件（绕开 hiddenTitleBar 下 NSTitlebarView 对纯 SwiftUI 按钮的点击劫持）

final class ChromeIconNSButton: NSButton {
    var symbolName: String = "" { didSet { if oldValue != symbolName { needsDisplay = true } } }
    var isActiveState: Bool = false { didSet { if oldValue != isActiveState { needsDisplay = true } } }
    var onTrigger: (() -> Void)?
    var makeMenu: (() -> NSMenu)?

    private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
    private var menuOpen = false { didSet { if oldValue != menuOpen { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 22) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        target = self
        action = #selector(handleClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovering = false }
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { hovering = true }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let makeMenu {
            menuOpen = true
            let menu = makeMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 3), in: self)
            menuOpen = false
            hovering = false
            return
        }
        super.mouseDown(with: event)
    }

    @objc private func handleClick() {
        guard isEnabled else { return }
        onTrigger?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        if isEnabled && (isHighlighted || menuOpen) {
            NSColor.labelColor.withAlphaComponent(0.20).setFill()
            pill.fill()
        } else if isActiveState && isEnabled {
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            pill.fill()
        } else if hovering && isEnabled {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            pill.fill()
        }

        guard !symbolName.isEmpty,
              let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) else { return }
        let weight: NSFont.Weight = isActiveState ? .medium : .regular
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: weight)
        guard let configured = base.withSymbolConfiguration(config) else { return }
        let alpha: CGFloat
        if !isEnabled {
            alpha = 0.25
        } else if isActiveState || hovering || isHighlighted {
            alpha = 0.96
        } else {
            alpha = 0.68
        }
        let tinted = Self.tintedImage(configured, color: NSColor.labelColor.withAlphaComponent(alpha))
        let size = tinted.size
        let rect = NSRect(
            x: round((bounds.width - size.width) / 2),
            y: round((bounds.height - size.height) / 2),
            width: size.width,
            height: size.height
        )
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    fileprivate static func tintedImage(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        copy.isTemplate = false
        return copy
    }
}

/// 原生图标下拉菜单按钮（收藏/最近、筛选与排序共用）
struct ChromeMenuButton: NSViewRepresentable {
    let symbol: String
    let help: String
    var isOn: Bool = false
    let makeMenu: () -> NSMenu
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> ChromeIconNSButton {
        let button = ChromeIconNSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        configure(button)
        return button
    }

    func updateNSView(_ button: ChromeIconNSButton, context: Context) {
        configure(button)
    }

    private func configure(_ button: ChromeIconNSButton) {
        button.symbolName = symbol
        button.isActiveState = isOn
        button.isEnabled = isEnabled
        button.toolTip = help
        button.makeMenu = makeMenu
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
}

/// 原生模式分段按钮（翻阅 / 网格 / 瀑布流 / 通读）
final class ChromeSegmentNSButton: NSButton {
    var symbolName: String = "" { didSet { if oldValue != symbolName { needsDisplay = true } } }
    var segmentTitle: String? { didSet { if oldValue != segmentTitle { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var isSelectedSegment: Bool = false { didSet { if oldValue != isSelectedSegment { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var onTrigger: (() -> Void)?

    private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: isSelectedSegment ? 72 : 36, height: 22)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        target = self
        action = #selector(handleClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovering = false }
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { hovering = true }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    @objc private func handleClick() {
        guard isEnabled else { return }
        onTrigger?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if isSelectedSegment {
            let base = NSColor.controlAccentColor
            (isEnabled ? base : base.withAlphaComponent(0.45)).setFill()
            pill.fill()
        } else if isEnabled && isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.16).setFill()
            pill.fill()
        } else if isEnabled && hovering {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            pill.fill()
        }

        let fg: NSColor = isSelectedSegment
            ? NSColor.white.withAlphaComponent(isEnabled ? 1.0 : 0.7)
            : NSColor.labelColor.withAlphaComponent(isEnabled ? 0.85 : 0.3)

        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config)
            .map { ChromeIconNSButton.tintedImage($0, color: fg) }

        if let label = segmentTitle, isSelectedSegment {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: fg,
            ]
            let textSize = (label as NSString).size(withAttributes: attrs)
            let iconSize = icon?.size ?? .zero
            let gap: CGFloat = icon == nil ? 0 : 4
            let totalWidth = iconSize.width + gap + textSize.width
            var x = round((bounds.width - totalWidth) / 2)
            if let icon {
                let iconRect = NSRect(
                    x: x,
                    y: round((bounds.height - iconSize.height) / 2),
                    width: iconSize.width,
                    height: iconSize.height
                )
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += iconSize.width + gap
            }
            let textRect = NSRect(
                x: x,
                y: round((bounds.height - textSize.height) / 2),
                width: textSize.width,
                height: textSize.height
            )
            (label as NSString).draw(in: textRect, withAttributes: attrs)
        } else if let icon {
            let iconSize = icon.size
            let iconRect = NSRect(
                x: round((bounds.width - iconSize.width) / 2),
                y: round((bounds.height - iconSize.height) / 2),
                width: iconSize.width,
                height: iconSize.height
            )
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// 顶栏路径段可点击文字按钮（NSButton 承载，不被标题栏抢走点击）
struct ChromePathSegmentButton: NSViewRepresentable {
    let title: String
    let emphasized: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> PathButton {
        let button = PathButton(frame: .zero)
        configure(button)
        return button
    }

    func updateNSView(_ button: PathButton, context: Context) {
        configure(button)
    }

    private func configure(_ button: PathButton) {
        button.segmentText = title
        button.emphasized = emphasized
        button.onTrigger = action
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(emphasized ? .defaultHigh : .defaultLow, for: .horizontal)
    }

    final class PathButton: NSButton {
        var segmentText: String = "" {
            didSet {
                if oldValue != segmentText {
                    invalidateIntrinsicContentSize()
                    needsDisplay = true
                }
            }
        }
        var emphasized: Bool = false {
            didSet {
                if oldValue != emphasized {
                    invalidateIntrinsicContentSize()
                    needsDisplay = true
                }
            }
        }
        var onTrigger: (() -> Void)?
        private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private var textAttributes: [NSAttributedString.Key: Any] {
            [
                .font: NSFont.systemFont(ofSize: 12, weight: emphasized ? .semibold : .regular),
                .foregroundColor: emphasized ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ]
        }

        override var intrinsicContentSize: NSSize {
            let size = (segmentText as NSString).size(withAttributes: textAttributes)
            // 单段路径宽度封顶，避免超长中文目录名把顶栏和左栏顶出窗口边界
            return NSSize(width: min(ceil(size.width) + 6, 150), height: 22)
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isBordered = false
            title = ""
            setButtonType(.momentaryChange)
            target = self
            action = #selector(handleClick)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not supported") }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }

        @objc private func handleClick() { onTrigger?() }

        override func draw(_ dirtyRect: NSRect) {
            if isHighlighted || hovering {
                let pill = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
                NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08).setFill()
                pill.fill()
            }
            let attrs = textAttributes
            let size = (segmentText as NSString).size(withAttributes: attrs)
            let rect = NSRect(
                x: 3,
                y: round((bounds.height - size.height) / 2),
                width: max(0, bounds.width - 6),
                height: size.height
            )
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            var drawAttrs = attrs
            drawAttrs[.paragraphStyle] = style
            (segmentText as NSString).draw(in: rect, withAttributes: drawAttrs)
        }
    }
}

/// NSMenu 闭包动作辅助器（挂在 representedObject 上保持生命周期）
final class MenuActionBox: NSObject {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func invoke() {
        handler()
    }
}

extension NSMenuItem {
    static func action(_ title: String, state: NSControl.StateValue = .off, handler: @escaping () -> Void) -> NSMenuItem {
        let box = MenuActionBox(handler)
        let item = NSMenuItem(title: title, action: #selector(MenuActionBox.invoke), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        item.state = state
        return item
    }

    static func disabledHint(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

extension View {
    /// 底栏/面板等非标题栏 chrome 按钮
    func chromeButtonStyle() -> some View {
        buttonStyle(.borderless)
    }
}
