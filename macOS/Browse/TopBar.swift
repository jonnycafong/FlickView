import AppKit
import SwiftUI

/// Picture View 式右栏顶条：
/// - 左：路径面包屑（空态显示 FlickView；⌘F 时切换为内联搜索框；左栏折叠时自动补齐红绿灯预留宽度）+ 留白拖窗区
/// - 右：四种浏览模式纯单色图标 `▢ ⊞ ◫ 吕` ｜ `⛶` 适应窗口 · `◧` 侧栏开关 ｜ `≘` 筛选排序 · `📌` 置顶
struct TopBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            // 左栏收起且非全屏时，右栏顶条左侧让出红绿灯位置
            if !model.sidebarVisible && !model.isFullscreen {
                Color.clear.frame(width: 68, height: 22)
            }

            HStack(spacing: 0) {
                if searching || !browse.searchText.isEmpty {
                    searchField
                        .background(InteractionIsland())
                } else {
                    PathBar(browse: browse)
                        .background(InteractionIsland())
                }
                Spacer(minLength: 12)
                    .frame(maxHeight: .infinity)
                    .background(WindowDragRegion())
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()

            HStack(spacing: 3) {
                if browse.mode == .flick {
                    BarButton("arrow.uturn.backward", help: "返回（Esc）") {
                        browse.exitFlick()
                    }
                    BarDivider()
                }

                ForEach(BrowseMode.allCases, id: \.self) { mode in
                    BarButton(
                        Self.symbol(for: mode),
                        help: "\(mode.title)（\(String(mode.shortcut))）",
                        isOn: browse.hasLocation && browse.mode == mode
                    ) {
                        browse.setMode(mode)
                    }
                    .disabled(!browse.hasLocation)
                }

                if browse.hasLocation {
                    BarDivider()

                    BarButton("plus.magnifyingglass", help: "放大（⌘+）") {
                        browse.adjustZoom(+1)
                    }

                    BarButton("minus.magnifyingglass", help: "缩小（⌘−）") {
                        browse.adjustZoom(-1)
                    }
                }

                BarDivider()

                FilterMenu(browse: browse)

                BarButton(
                    "viewfinder",
                    help: model.isFullscreen ? "退出全屏" : "切换全屏",
                    isOn: model.isFullscreen
                ) {
                    (model.viewerWindow ?? NSApp.keyWindow)?.toggleFullScreen(nil)
                }

                BarButton(
                    "sidebar.left",
                    help: model.sidebarVisible ? "隐藏左栏（⌥⌘S）" : "显示左栏（⌥⌘S）",
                    isOn: model.sidebarVisible
                ) {
                    model.toggleSidebar()
                }

                BarDivider()

                BarButton(
                    model.windowPinned ? "pin.fill" : "pin",
                    help: model.windowPinned ? "取消窗口置顶" : "窗口置顶",
                    isOn: model.windowPinned
                ) {
                    model.toggleWindowPinned()
                }
            }
            .background(InteractionIsland())
        }
        .padding(.leading, model.sidebarVisible ? 12 : 8)
        .padding(.trailing, 10)
        .frame(height: 36)
        .background(Color.fvWindow)
        .onReceive(NotificationCenter.default.publisher(for: .flickviewFocusSearch)) { _ in
            guard browse.hasLocation else { return }
            searching = true
            searchFocused = true
        }
    }

    private static func symbol(for mode: BrowseMode) -> String {
        switch mode {
        case .flick: return "square"
        case .grid: return "square.grid.2x2"
        case .masonry: return "rectangle.3.offgrid"
        case .read: return "rectangle.grid.1x2"
        }
    }

    /// ⌘F 在路径位置展开搜索框；回车 / Esc 退出输入（空搜索词时收起）
    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.fvSecondary)
            TextField("搜索文件名或全文", text: $browse.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($searchFocused)
                .onSubmit { endSearch() }
                .onExitCommand {
                    browse.searchText = ""
                    endSearch()
                }
            BarButton("xmark.circle.fill", help: "清空搜索") {
                browse.searchText = ""
                endSearch()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.fvControl))
        .frame(maxWidth: 320)
    }

    private func endSearch() {
        searchFocused = false
        if browse.searchText.isEmpty { searching = false }
    }
}

/// 路径面包屑：支持点击任意祖先目录直接跳转；空态显示应用标题（对齐 Picture View）
private struct PathBar: View {
    @ObservedObject var browse: BrowserModel

    var body: some View {
        if let browser = browse.browser {
            PathSegments(browser: browser, onReveal: { browse.reveal($0) })
        } else if let only = browse.items.first {
            Text(only.url.path)
                .font(.system(size: 12))
                .foregroundStyle(.fvSecondary)
                .lineLimit(1)
                .truncationMode(.head)
        } else {
            Text("FlickView")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.fvSecondary)
        }
    }
}

private struct PathSegments: View {
    @ObservedObject var browser: FolderBrowser
    var onReveal: (URL) -> Void

    private struct Crumb: Identifiable {
        var id: String { url.path }
        let title: String
        let url: URL
    }

    var body: some View {
        let crumbs = buildCrumbs(for: browser.selected)
        HStack(spacing: 0) {
            if crumbs.count > 3 {
                Text("…/")
                    .font(.system(size: 12))
                    .foregroundStyle(.fvSecondary.opacity(0.65))
            }
            let visible = Array(crumbs.suffix(3))
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, crumb in
                if index > 0 {
                    Text("/")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.fvSecondary.opacity(0.6))
                }
                ChromePathSegmentButton(
                    title: crumb.title,
                    emphasized: index == visible.count - 1
                ) {
                    onReveal(crumb.url)
                }
                .fixedSize()
                .help(crumb.url.path)
                .layoutPriority(index == visible.count - 1 ? 2 : 1)
            }
        }
        .lineLimit(1)
    }

    private func buildCrumbs(for target: URL) -> [Crumb] {
        let home = FolderListing.normalized(URL(fileURLWithPath: NSHomeDirectory())).path
        let full = FolderListing.normalized(target).path
        if full == home {
            return [Crumb(title: "~", url: URL(fileURLWithPath: home))]
        }
        if full.hasPrefix(home + "/") {
            var list = [Crumb(title: "~", url: URL(fileURLWithPath: home))]
            var running = URL(fileURLWithPath: home)
            let parts = full.dropFirst(home.count + 1).split(separator: "/").map(String.init)
            for part in parts {
                running = running.appendingPathComponent(part)
                list.append(Crumb(title: part, url: running))
            }
            return list
        }
        if full == "/" {
            return [Crumb(title: "/", url: URL(fileURLWithPath: "/"))]
        }
        var list: [Crumb] = []
        var running = URL(fileURLWithPath: "/")
        for part in full.split(separator: "/").map(String.init) {
            running = running.appendingPathComponent(part)
            list.append(Crumb(title: part, url: running))
        }
        return list
    }
}

/// 顶栏与左栏共用图标按钮（原生 NSButton 承载，标题栏安全且禁用态清晰置灰）
struct BarButton: NSViewRepresentable {
    let symbol: String
    let help: String
    var isOn = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ symbol: String, help: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.isOn = isOn
        self.action = action
    }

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
        button.onTrigger = action
        button.makeMenu = nil
        button.frame.size = NSSize(width: 24, height: 22)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChromeIconNSButton, context: Context) -> CGSize? {
        CGSize(width: 24, height: 22)
    }
}

private struct BarDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.fvSeparator)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
    }
}
