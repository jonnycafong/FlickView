import Foundation

/// 左栏导航状态：当前目录（左栏列出它的子文件夹）/ 选中文件夹（主区显示它）。
/// 默认（lockToRoot = false）对齐 Picture View：可通过 `../` 自由向上访问任意可读父目录；
/// 同时维护浏览历史栈（backStack / forwardStack），支持前进/返回上一步。
@MainActor
final class FolderBrowser: ObservableObject {
    struct Snapshot: Equatable {
        let root: URL
        let cwd: URL
        let selected: URL
    }

    static let maxHistory = 100

    let lockToRoot: Bool
    @Published private(set) var root: URL
    @Published private(set) var cwd: URL
    @Published private(set) var selected: URL
    /// 当前目录的直接子文件夹（左栏内容）；缓存，只在当前目录变化或显式刷新时重新列举
    @Published private(set) var siblings: [URL] = []
    @Published private(set) var backStack: [Snapshot] = []
    @Published private(set) var forwardStack: [Snapshot] = []

    init(root: URL, lockToRoot: Bool = false) {
        let url = FolderListing.normalized(root)
        self.lockToRoot = lockToRoot
        self.root = url
        self.cwd = url
        self.selected = url
        reloadSiblings()
    }

    /// 重新列举当前目录（FSEvents / 刷新按钮）
    func reloadSiblings() {
        siblings = FolderListing.subfolders(of: cwd)
    }

    /// 可向上进入的父目录（根目录 `/` 或无读取权限时为 nil）
    var parentDirectory: URL? {
        let parent = FolderListing.normalized(cwd.deletingLastPathComponent())
        guard parent.path != cwd.path else { return nil }
        if lockToRoot {
            guard cwd.path != root.path else { return nil }
            let rootPrefix = root.path == "/" ? "/" : root.path + "/"
            guard parent.path == root.path || parent.path.hasPrefix(rootPrefix) else { return nil }
        }
        guard FolderListing.isReadable(parent) else { return nil }
        return parent
    }

    var canGoUp: Bool { parentDirectory != nil }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    private var currentSnapshot: Snapshot {
        Snapshot(root: root, cwd: cwd, selected: selected)
    }

    private func pushHistory(_ snapshot: Snapshot) {
        if backStack.last != snapshot {
            backStack.append(snapshot)
            if backStack.count > Self.maxHistory {
                backStack.removeFirst(backStack.count - Self.maxHistory)
            }
        }
        forwardStack.removeAll()
    }

    func select(_ folder: URL) {
        let target = FolderListing.normalized(folder)
        guard target.path != selected.path else { return }
        pushHistory(currentSnapshot)
        selected = target
    }

    /// 双击进入：有子文件夹 → 当前目录变为它并选中第一个子文件夹；没有 → 只选中，返回 false
    @discardableResult
    func enter(_ folder: URL) -> Bool {
        let url = FolderListing.normalized(folder)
        let children = FolderListing.subfolders(of: url)
        let before = currentSnapshot
        guard let first = children.first else {
            if selected.path != url.path {
                pushHistory(before)
                selected = url
            }
            return false
        }
        pushHistory(before)
        cwd = url
        siblings = children
        selected = first
        return true
    }

    /// 回上一级父目录（`../`）：选中刚离开的目录；已在 `/` 或受限时无操作
    @discardableResult
    func goUp() -> Bool {
        guard let parent = parentDirectory else { return false }
        let before = currentSnapshot
        let leaving = cwd
        pushHistory(before)
        cwd = parent
        if !lockToRoot {
            let rootPrefix = root.path == "/" ? "/" : root.path + "/"
            if parent.path != root.path && !parent.path.hasPrefix(rootPrefix) {
                root = parent
            }
        }
        reloadSiblings()
        selected = leaving
        return true
    }

    /// 返回上一步访问过的目录/选中项
    @discardableResult
    func goBack() -> Bool {
        guard let prev = backStack.popLast() else { return false }
        forwardStack.append(currentSnapshot)
        root = prev.root
        if cwd.path != prev.cwd.path {
            cwd = prev.cwd
            reloadSiblings()
        }
        selected = prev.selected
        return true
    }

    /// 前进到下一步访问过的目录/选中项
    @discardableResult
    func goForward() -> Bool {
        guard let next = forwardStack.popLast() else { return false }
        backStack.append(currentSnapshot)
        root = next.root
        if cwd.path != next.cwd.path {
            cwd = next.cwd
            reloadSiblings()
        }
        selected = next.selected
        return true
    }

    /// 点击顶栏路径中的某一级：根及根以内保持原行为，无沙盒下点击根以上的祖先目录直接跳到该祖先目录
    func reveal(_ folder: URL) {
        let url = FolderListing.normalized(folder)
        let rootPrefix = root.path == "/" ? "/" : root.path + "/"
        let withinRoot = url.path == root.path || url.path.hasPrefix(rootPrefix)

        if lockToRoot && !withinRoot { return }
        guard FolderListing.isReadable(url) else { return }

        let newRoot: URL
        let newCwd: URL
        if !withinRoot {
            newRoot = url
            newCwd = url
        } else if url.path == root.path {
            newRoot = root
            newCwd = root
        } else {
            newRoot = root
            newCwd = FolderListing.normalized(url.deletingLastPathComponent())
        }

        guard newRoot.path != root.path || newCwd.path != cwd.path || url.path != selected.path else { return }
        pushHistory(currentSnapshot)
        root = newRoot
        cwd = newCwd
        reloadSiblings()
        selected = url
    }

    /// J/K：在当前目录的子文件夹中移动选中；越界返回 false
    @discardableResult
    func moveSelection(_ delta: Int) -> Bool {
        let list = siblings
        guard let index = list.firstIndex(where: { $0.path == selected.path }) else {
            guard delta > 0, let first = list.first else { return false }
            if selected.path != first.path {
                pushHistory(currentSnapshot)
                selected = first
            }
            return true
        }
        let target = index + delta
        guard list.indices.contains(target) else { return false }
        pushHistory(currentSnapshot)
        selected = list[target]
        return true
    }
}
