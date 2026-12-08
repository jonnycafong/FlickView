import SwiftUI

/// 双端共享通知：chrome 显隐切换（iOS WKWebView JS 桥 / 图片与文本手势识别器 / SwiftUI tap 共用）
extension Notification.Name {
    static let flickviewChromeToggle = Notification.Name("flickviewChromeToggle")
    /// 翻阅里双击图片：窗口在整图 / 100% / 200% 之间切换（由 macOS 外壳监听）
    static let flickviewToggleWindowSize = Notification.Name("flickviewToggleWindowSize")
    /// 翻阅视频时按空格键切换播放 / 暂停
    static let flickviewToggleVideoPlayPause = Notification.Name("flickviewToggleVideoPlayPause")
}

/// 双端共享的语义色（跟随 effectiveAppearance / 系统外观，视图内零主题分支）
extension Color {
    static var fvLabel: Color {
        #if os(macOS)
        Color(nsColor: .labelColor)
        #else
        Color(uiColor: .label)
        #endif
    }
    static var fvSecondary: Color {
        #if os(macOS)
        Color(nsColor: .secondaryLabelColor)
        #else
        Color(uiColor: .secondaryLabel)
        #endif
    }
    static var fvControl: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    static var fvWindow: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    static var fvSeparator: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
    }
}

// ShapeStyle 便捷写法（.fvLabel 等可直接用于 foregroundStyle）
extension ShapeStyle where Self == Color {
    static var fvLabel: Color { Color.fvLabel }
    static var fvSecondary: Color { Color.fvSecondary }
    static var fvControl: Color { Color.fvControl }
    static var fvWindow: Color { Color.fvWindow }
    static var fvSeparator: Color { Color.fvSeparator }
}

/// 双端共享的通用视图：空态、按键提示、边界提示浮层
/// （macOS ViewerScreen 与 iOS 沉浸外壳共用；BaseCardRenderer 兜底也引用 EmptyStateView）
/// 1D：语义色改造——跟随主题（preferredColorScheme 驱动 effectiveAppearance），
///     视图内不做主题分支；macOS 空态带「打开文件/文件夹」按钮与拖放提示

struct EmptyStateView: View {
    var note: String?
    /// 1F-B：显式打开入口（无来源无文件时的单按钮）；iOS 侧保持导入指引
    var showOpenActions: Bool = false
    var onOpen: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("FlickView")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.fvLabel)
            #if os(macOS)
            if showOpenActions {
                Button("打开") { onOpen?() }
                    .controlSize(.large)
                    .padding(.top, 2)
                Text("或将文件夹拖到此处")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, -4)
            } else {
                Text("按 ⌘O 打开文件开始翻阅")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    KeyHint("⌘O", label: "打开")
                    KeyHint("← →", label: "翻阅")
                    KeyHint("Tab", label: "源码")
                }
                .padding(.top, 8)
            }
            #else
            Text("导入文件或授权一个文件夹，开始翻阅")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            #endif
            if let note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange.opacity(0.8))
                    .padding(.horizontal, 24)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

struct KeyHint: View {
    let key: String
    let label: String

    init(_ key: String, label: String) {
        self.key = key
        self.label = label
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(.fvControl.opacity(0.9)))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

struct EdgeHintView: View {
    var kind: EdgeHintKind?

    var body: some View {
        VStack {
            Spacer()
            if let kind {
                Text(kind.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.fvLabel)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.fvControl).shadow(color: .black.opacity(0.18), radius: 5, y: 2))
                    .padding(.bottom, 64)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: kind)
        .allowsHitTesting(false)
    }
}
