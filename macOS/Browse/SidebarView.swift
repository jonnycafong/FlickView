import AppKit
import SwiftUI

/// 左栏样式（持久化）
enum SidebarStyle: String {
    case list, thumbnails

    static let storageKey = "browse.sidebarStyle"

    static var current: SidebarStyle {
        get { UserDefaults.standard.string(forKey: storageKey).flatMap(SidebarStyle.init(rawValue:)) ?? .list }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storageKey) }
    }
}

/// Picture View 式全高左栏：
/// - 第 1 排（与红绿灯同高）：红绿灯预留 + 样式切换（◫/列表）· 刷新（↻）· 后退/前进（←/→）
/// - 第 2 排：`★ 收藏`（切换收藏面板 ↔ 当前目录列表） `|` `📁 打开`
/// - 主体：目录模式顶部提供 `../`（一键回上一级父目录）+ 当前目录与子文件夹；收藏模式展示收藏与最近打开；未打开且无记录时显示空盒 `.../`
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel
    @AppStorage(SidebarStyle.storageKey) private var sidebarStyle: SidebarStyle = .list
    @State private var showingFavorites = false

    var body: some View {
        VStack(spacing: 0) {
            topControlRow
            favoritesAndOpenRow
            Rectangle().fill(Color.fvSeparator).frame(height: 1)

            Group {
                if showingFavorites {
                    LocationsColumn(
                        favorites: model.favorites,
                        recent: model.recent,
                        currentCwd: browse.browser?.cwd,
                        onSelectLocation: { url in
                            showingFavorites = false
                            model.handleDroppedURL(url)
                        }
                    )
                } else if let browser = browse.browser {
                    FolderColumn(browser: browser, browse: browse, favorites: model.favorites)
                } else if !model.favorites.items.isEmpty || !model.recent.items.isEmpty {
                    LocationsColumn(
                        favorites: model.favorites,
                        recent: model.recent,
                        currentCwd: nil,
                        onSelectLocation: { url in
                            showingFavorites = false
                            model.handleDroppedURL(url)
                        }
                    )
                } else {
                    emptySidebarPlaceholder
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.fvControl.opacity(0.45))
        .onChange(of: browse.browser?.root.path) { _, newPath in
            if newPath != nil {
                showingFavorites = false
            }
        }
    }

    /// 第 1 排：红绿灯 + 左栏操作图标（◫ 样式 · ↻ 刷新 · ← 后退 · → 前进）
    private var topControlRow: some View {
        HStack(spacing: 2) {
            if !model.isFullscreen {
                Color.clear.frame(width: 68, height: 22)
            }
            Spacer(minLength: 4)
                .frame(maxHeight: .infinity)
                .background(WindowDragRegion())
            HStack(spacing: 2) {
                BarButton(
                    sidebarStyle == .list ? "squares.leading.rectangle" : "list.bullet",
                    help: "左栏样式：缩略封面 / 列表"
                ) {
                    sidebarStyle = sidebarStyle == .list ? .thumbnails : .list
                }
                BarButton("arrow.clockwise", help: "刷新当前目录") {
                    browse.refresh()
                }
                .disabled(!browse.hasLocation)
                BarButton("arrow.left", help: "返回上一步（⌘[）") {
                    browse.goBack()
                }
                .disabled(!browse.canGoBack)
                BarButton("arrow.right", help: "前进（⌘]）") {
                    browse.goForward()
                }
                .disabled(!browse.canGoForward)
            }
            .background(InteractionIsland())
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    /// 第 2 排：对齐 Picture View 的 `★ 收藏 | 📁 打开`
    private var favoritesAndOpenRow: some View {
        let isFavPanelActive = showingFavorites || (browse.browser == nil && (!model.favorites.items.isEmpty || !model.recent.items.isEmpty))
        return HStack(spacing: 4) {
            SidebarFavoriteSwitchButton(isActive: isFavPanelActive) {
                if browse.browser != nil {
                    showingFavorites.toggle()
                } else {
                    showingFavorites.toggle()
                }
            }
            Spacer(minLength: 4)
            Rectangle()
                .fill(Color.fvSeparator)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)
            BarButton("folder", help: "打开文件夹或文件…（⌘O）") {
                model.openViaPanel()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(InteractionIsland())
    }

    /// 对齐 Picture View 空态左栏：空盒图标 + `.../`
    private var emptySidebarPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .ultraLight))
                .foregroundStyle(.fvSecondary.opacity(0.45))
            Text(".../")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.fvSecondary.opacity(0.45))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 左栏 `★ 收藏` 面板切换按钮（NSButton 承载）
private struct SidebarFavoriteSwitchButton: NSViewRepresentable {
    let isActive: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> SwitchButton {
        let button = SwitchButton(frame: .zero)
        configure(button)
        return button
    }

    func updateNSView(_ button: SwitchButton, context: Context) {
        configure(button)
    }

    private func configure(_ button: SwitchButton) {
        button.isActivePanel = isActive
        button.onTrigger = action
        button.toolTip = isActive ? "返回目录列表" : "查看收藏与最近打开"
    }

    final class SwitchButton: NSButton {
        var isActivePanel = false { didSet { if oldValue != isActivePanel { needsDisplay = true } } }
        var onTrigger: (() -> Void)?
        private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 72, height: 24) }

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
            if isActivePanel || hovering || isHighlighted {
                let pill = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
                let alpha: CGFloat = isHighlighted ? 0.16 : (isActivePanel ? 0.12 : 0.08)
                NSColor.labelColor.withAlphaComponent(alpha).setFill()
                pill.fill()
            }
            let fg = isActivePanel ? NSColor.labelColor : NSColor.labelColor.withAlphaComponent(0.82)
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            if let base = NSImage(systemSymbolName: "star.fill", accessibilityDescription: "收藏")?.withSymbolConfiguration(config) {
                let copy = NSImage(size: base.size, flipped: false) { rect in
                    base.draw(in: rect)
                    fg.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                let iconRect = NSRect(
                    x: 6,
                    y: round((bounds.height - copy.size.height) / 2),
                    width: copy.size.width,
                    height: copy.size.height
                )
                copy.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: isActivePanel ? .semibold : .medium),
                .foregroundColor: fg,
            ]
            let text = "收藏" as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(
                in: NSRect(x: 26, y: round((bounds.height - size.height) / 2), width: size.width, height: size.height),
                withAttributes: attrs
            )
        }
    }
}

// MARK: - 文件夹列

private struct FolderColumn: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browser: FolderBrowser
    @ObservedObject var browse: BrowserModel
    @ObservedObject var favorites: FavoritesStore
    @AppStorage(SidebarStyle.storageKey) private var style: SidebarStyle = .list
    @StateObject private var counts = FolderCounts()
    /// 列表模式下点击 `>` 下拉展开的子目录路径集合与子目录缓存
    @State private var expandedPaths: Set<String> = []
    @State private var childrenCache: [String: [URL]] = [:]

    private struct FolderNode: Identifiable {
        var id: String { url.path }
        let url: URL
        let depth: Int
    }

    private func visibleNodes(from roots: [URL]) -> [FolderNode] {
        guard style == .list else {
            return roots.map { FolderNode(url: $0, depth: 0) }
        }
        var result: [FolderNode] = []
        func append(_ folders: [URL], depth: Int) {
            for folder in folders {
                result.append(FolderNode(url: folder, depth: depth))
                if depth < 8, expandedPaths.contains(folder.path), let children = childrenCache[folder.path] {
                    append(children, depth: depth + 1)
                }
            }
        }
        append(roots, depth: 0)
        return result
    }

    private func toggleExpand(_ folder: URL) {
        let path = folder.path
        if expandedPaths.contains(path) {
            withAnimation(.easeInOut(duration: 0.14)) {
                expandedPaths.remove(path)
            }
            return
        }
        if childrenCache[path] != nil {
            withAnimation(.easeInOut(duration: 0.14)) {
                expandedPaths.insert(path)
            }
            return
        }
        Task {
            let children = await Task.detached(priority: .userInitiated) {
                FolderListing.subfolders(of: folder)
            }.value
            childrenCache[path] = children
            withAnimation(.easeInOut(duration: 0.14)) {
                expandedPaths.insert(path)
            }
        }
    }

    var body: some View {
        let folders = browser.siblings
        let nodes = visibleNodes(from: folders)
        VStack(spacing: 0) {
            currentFolderBar
            Rectangle().fill(Color.fvSeparator.opacity(0.6)).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: style == .list ? 1 : 6) {
                        // Picture View 标志性的 `../` 返回上一级父目录行（单击即上退）
                        if let parent = browser.parentDirectory {
                            parentRow(parent)
                        }

                        if nodes.isEmpty {
                            Text("当前目录无子文件夹")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.fvSecondary.opacity(0.75))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 18)
                                .frame(maxWidth: .infinity, alignment: .center)
                        } else {
                            ForEach(nodes) { node in
                                row(node.url, depth: node.depth)
                                    .id(node.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { enter(node.url) }
                                    .onTapGesture { browse.select(node.url) }
                                    .onAppear { counts.request(node.url) }
                                    .contextMenu { folderContextMenu(for: node.url) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onAppear { proxy.scrollTo(browser.selected.path, anchor: .center) }
                .onChange(of: browser.selected.path) { _, newPath in
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(newPath, anchor: .center)
                    }
                }
                .onChange(of: browser.cwd.path) { _, _ in
                    expandedPaths.removeAll()
                }
            }
        }
    }

    /// 当前所在目录条：点击查看该目录自身文件，右侧 ☆ 一键收藏/取消收藏当前目录
    private var currentFolderBar: some View {
        let isSelfSelected = browser.selected.path == browser.cwd.path
        let favorited = favorites.contains(browser.cwd)
        let title = browser.cwd.path == "/" ? "/" : browser.cwd.lastPathComponent
        return HStack(spacing: 6) {
            Button {
                browse.select(browser.cwd)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(isSelfSelected ? Color.accentColor : .fvSecondary)
                    Text(title)
                        .font(.system(size: 12, weight: isSelfSelected ? .semibold : .medium))
                        .foregroundStyle(isSelfSelected ? .fvLabel : .fvSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .chromeButtonStyle()
            .help("查看「\(title)」内的文件")

            BarButton(
                favorited ? "star.fill" : "star",
                help: favorited ? "取消收藏此目录" : "收藏此目录",
                isOn: favorited
            ) {
                toggleFavorite(browser.cwd)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
    }

    private func parentRow(_ parent: URL) -> some View {
        let parentName = parent.path == "/" ? "/" : parent.lastPathComponent
        return Button {
            browse.goUp()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.turn.left.up")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.fvSecondary)
                    .frame(width: 14)
                Text("../")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.fvLabel)
                Text(parentName)
                    .font(.system(size: 11))
                    .foregroundStyle(.fvSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .chromeButtonStyle()
        .help("返回上一级目录「\(parentName)」（⌘↑）")
    }

    @ViewBuilder
    private func folderContextMenu(for folder: URL) -> some View {
        if counts.hasSubfolders[folder.path] == true {
            Button("进入子文件夹") { enter(folder) }
        }
        let isFav = favorites.contains(folder)
        Button(isFav ? "取消收藏" : "添加到收藏") {
            toggleFavorite(folder)
        }
        Divider()
        Button("在 Finder 中显示") {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    private func toggleFavorite(_ folder: URL) {
        if favorites.contains(folder) {
            favorites.remove(folder)
            model.showNotice("已取消收藏")
        } else if favorites.add(folder) {
            model.showNotice("已收藏「\(folder.lastPathComponent)」")
        }
    }

    private func enter(_ folder: URL) {
        if !browse.enter(folder) {
            model.showNotice("「\(folder.lastPathComponent)」没有子文件夹")
        }
    }

    @ViewBuilder
    private func row(_ folder: URL, depth: Int) -> some View {
        let selected = folder.path == browser.selected.path
        let readable = counts.readable[folder.path] ?? true
        let countText = counts.label(for: folder)
        let expanded = expandedPaths.contains(folder.path)
        if style == .list {
            HStack(spacing: 6) {
                Image(systemName: readable ? "folder.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? .white : (readable ? Color.accentColor : .orange))
                    .frame(width: 14)
                Text(folder.lastPathComponent)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if counts.hasSubfolders[folder.path] == true {
                    Button {
                        toggleExpand(folder)
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(selected ? .white : .fvSecondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .chromeButtonStyle()
                    .help(expanded ? "收起子文件夹" : "展开子文件夹")
                }
                Text(countText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(selected ? .white.opacity(0.85) : .fvSecondary)
            }
            .foregroundStyle(selected ? .white : .fvLabel)
            .padding(.leading, 10 + CGFloat(depth) * 14)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(selected ? Color.accentColor : .clear)
                    .padding(.horizontal, 4)
            )
        } else {
            VStack(spacing: 5) {
                FolderCover(folder: folder, browse: browse, readable: readable)
                    .frame(height: 114)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                    )
                Text("\(folder.lastPathComponent) · \(countText)")
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .fvLabel : .fvSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
    }
}

/// 文件夹封面：里面（含子文件夹、按当前排序）前 3 个文件的缩略图叠放
private struct FolderCover: View {
    let folder: URL
    @ObservedObject var browse: BrowserModel
    let readable: Bool
    @State private var preview: [BrowseItem] = []

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(Color.fvSeparator.opacity(0.45))
            if !readable {
                Text("无法读取").font(.system(size: 11)).foregroundStyle(.fvSecondary)
            } else if preview.isEmpty {
                Image(systemName: "folder")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.fvSecondary.opacity(0.6))
            }
            ForEach(Array(preview.enumerated()), id: \.element.id) { index, item in
                ThumbnailImage(item: item, width: 120)
                    .frame(width: 108, height: 84)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                    .rotationEffect(.degrees([-7, 5, -1][index]))
                    .offset(x: [-13, 13, 0][index])
            }
        }
        .task(id: folder.path + browse.filter.sort.rawValue) {
            let sort = browse.filter.sort
            let target = folder
            preview = await Task.detached(priority: .utility) {
                var filter = BrowseFilter()
                filter.sort = sort
                filter.includeSubfolders = true
                return FolderListing.items(in: target, filter: filter, maxItems: 3)
            }.value
        }
    }
}

/// 子文件夹的递归文件数 / 是否可读 / 是否还有子文件夹（后台计算，不阻塞列表）
@MainActor
private final class FolderCounts: ObservableObject {
    @Published private(set) var counts: [String: Int] = [:]
    @Published private(set) var readable: [String: Bool] = [:]
    @Published private(set) var hasSubfolders: [String: Bool] = [:]
    private var requested: Set<String> = []

    nonisolated static let limit = 10_000

    func label(for folder: URL) -> String {
        guard let count = counts[folder.path] else { return "…" }
        return count >= Self.limit ? "\(Self.limit)+" : "\(count)"
    }

    func request(_ folder: URL) {
        guard requested.insert(folder.path).inserted else { return }
        let path = folder.path
        Task {
            let result = await Task.detached(priority: .utility) {
                (FolderListing.fileCount(in: folder, limit: Self.limit),
                 FolderListing.isReadable(folder),
                 !FolderListing.subfolders(of: folder).isEmpty)
            }.value
            counts[path] = result.0
            readable[path] = result.1
            hasSubfolders[path] = result.2
        }
    }
}

// MARK: - 收藏与最近打开面板

private struct LocationsColumn: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var favorites: FavoritesStore
    @ObservedObject var recent: RecentStore
    let currentCwd: URL?
    let onSelectLocation: (URL) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if let cwd = currentCwd, !favorites.contains(cwd) {
                    Button {
                        if favorites.add(cwd) {
                            model.showNotice("已收藏「\(cwd.lastPathComponent)」")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.accentColor)
                            Text("收藏当前目录「\(cwd.lastPathComponent)」")
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .chromeButtonStyle()
                    .foregroundStyle(.fvLabel)
                    Rectangle().fill(Color.fvSeparator.opacity(0.5)).frame(height: 1).padding(.vertical, 4)
                }

                sectionTitle("收藏目录")
                if favorites.items.isEmpty {
                    hint("右键文件夹或点击目录旁 ☆ 即可收藏")
                }
                ForEach(favorites.items) { favorite in
                    locationRow(favorite.displayName, subtitle: favorite.displayPath, symbol: "folder.fill") {
                        if let url = favorites.resolve(favorite) {
                            onSelectLocation(url)
                        } else {
                            model.showNotice("收藏的位置不可用")
                        }
                    }
                    .contextMenu {
                        Button("移除收藏") { favorites.remove(id: favorite.id) }
                    }
                }

                sectionTitle("最近打开").padding(.top, 10)
                if recent.items.isEmpty {
                    hint("暂无记录")
                }
                ForEach(recent.items) { item in
                    locationRow(item.displayName, subtitle: item.displayPath, symbol: "clock") {
                        if let url = recent.resolve(item) {
                            onSelectLocation(url)
                        } else {
                            model.showNotice("文件不可用，已从最近记录移除")
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.fvSecondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.fvSecondary.opacity(0.8))
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
    }

    private func locationRow(_ title: String, subtitle: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .chromeButtonStyle()
        .foregroundStyle(.fvLabel)
        .help(subtitle)
    }
}
