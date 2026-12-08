import Foundation
import SwiftUI

/// 四种查看模式（spec §3.3）
enum BrowseMode: String, CaseIterable, Codable {
    case flick, grid, masonry, read

    var title: String {
        switch self {
        case .flick: return "翻阅"
        case .grid: return "网格"
        case .masonry: return "瀑布流"
        case .read: return "通读"
        }
    }

    var shortcut: Character {
        switch self {
        case .flick: return "1"
        case .grid: return "2"
        case .masonry: return "3"
        case .read: return "4"
        }
    }
}

/// 浏览状态：打开的位置、选中文件夹的文件、模式、筛选、缩放、搜索；翻阅队列交给 ViewerModel
@MainActor
final class BrowserModel: ObservableObject {
    let registry: RendererRegistry
    let caches: RenderCaches
    let viewer: ViewerModel
    /// 本次会话已处理（保留）的文件：重建翻阅队列时排除
    var processedFiles: () -> Set<URL> = { [] }

    @Published private(set) var browser: FolderBrowser?
    @Published private(set) var rootBackStack: [FolderBrowser] = []
    @Published private(set) var rootForwardStack: [FolderBrowser] = []
    @Published var mode: BrowseMode {
        didSet {
            if mode != .flick { defaults.set(mode.rawValue, forKey: Keys.mode) }
        }
    }
    private(set) var modeBeforeFlick: BrowseMode = .grid
    @Published var filter: BrowseFilter {
        didSet {
            guard filter != oldValue else { return }
            if let data = try? JSONEncoder().encode(filter) { defaults.set(data, forKey: Keys.filter) }
            viewer.loops = filter.loop
            refresh(rebuildFlickQueue: filter.kinds != oldValue.kinds || filter.includeSubfolders != oldValue.includeSubfolders || filter.sort != oldValue.sort)
        }
    }
    @Published private(set) var items: [BrowseItem] = []
    @Published var selectedIndex = 0
    @Published var zoom: CGFloat {
        didSet { defaults.set(Double(zoom), forKey: Keys.zoom) }
    }
    @Published var flickZoom: CGFloat = 1
    @Published var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            scheduleSearch()
        }
    }
    @Published private(set) var searchMatches: Set<URL>?
    /// 只打开了单个文件且无同目录权限时的提示（spec §3.6）
    @Published private(set) var singleFileNote: String?
    /// 选中的文件夹无法读取（沙盒无权限等）：主区显示「无法读取这个文件夹」
    @Published private(set) var selectedFolderUnreadable = false
    /// 后台递归扫描子文件夹中（超大目录时避免主线程卡顿与空态闪烁）
    @Published private(set) var isScanning = false
    /// 递归结果达到上限（如 Downloads 10000+）时置为 true，界面给温和提示
    @Published private(set) var isTruncated = false
    /// 点了「翻阅」但当前列表为空时回调（由 AppModel 接到横幅）；避免静默无响应
    var onCannotEnterFlick: (() -> Void)?

    static let zoomRange: ClosedRange<CGFloat> = 0.6...2.4
    static let zoomStep: CGFloat = 0.2
    static let flickZoomRange: ClosedRange<CGFloat> = 0.4...3.0
    static let flickZoomStep: CGFloat = 0.15
    static let maxRecursiveItems = 2_000

    private enum Keys {
        static let mode = "browse.mode"
        static let filter = "browse.filter"
        static let zoom = "browse.zoom"
        static let defaultSubfoldersV2 = "browse.filter.defaultSubfoldersV2"
    }

    private let defaults: UserDefaults
    private let watcher = FSEventWatcher()
    private var allItems: [BrowseItem] = []
    private var searchTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0

    init(registry: RendererRegistry, caches: RenderCaches, viewer: ViewerModel, defaults: UserDefaults = .standard) {
        self.registry = registry
        self.caches = caches
        self.viewer = viewer
        self.defaults = defaults
        let storedMode = defaults.string(forKey: Keys.mode).flatMap(BrowseMode.init(rawValue:))
        self.mode = (storedMode == .flick ? nil : storedMode) ?? .grid
        var storedFilter = defaults.data(forKey: Keys.filter).flatMap { try? JSONDecoder().decode(BrowseFilter.self, from: $0) } ?? BrowseFilter()
        // 旧筛选存的是「当时的全部类型」。文档与视频是后加的，自动补进全选避免被藏起来。
        let beforeDocuments = Set(FileKind.allCases).subtracting([.document, .video])
        let beforeVideo = Set(FileKind.allCases).subtracting([.video])
        if storedFilter.kinds == beforeDocuments || storedFilter.kinds == beforeVideo {
            storedFilter.kinds.insert(.document)
            storedFilter.kinds.insert(.video)
        }
        // 新版默认开启「包含子文件夹」，选中任意父目录即展示其下全部资料（一次性迁移旧配置）
        if !defaults.bool(forKey: Keys.defaultSubfoldersV2) {
            storedFilter.includeSubfolders = true
            defaults.set(true, forKey: Keys.defaultSubfoldersV2)
            if let data = try? JSONEncoder().encode(storedFilter) {
                defaults.set(data, forKey: Keys.filter)
            }
        }
        self.filter = storedFilter
        let storedZoom = defaults.object(forKey: Keys.zoom) as? Double
        self.zoom = storedZoom.map { CGFloat($0) }.map { min(max($0, Self.zoomRange.lowerBound), Self.zoomRange.upperBound) } ?? 1
        viewer.loops = filter.loop
    }

    var hasLocation: Bool { browser != nil || !allItems.isEmpty }
    var canGoBack: Bool { (browser?.canGoBack ?? false) || !rootBackStack.isEmpty }
    var canGoForward: Bool { (browser?.canGoForward ?? false) || !rootForwardStack.isEmpty }

    private func pushRootHistory(_ previous: FolderBrowser?) {
        guard let previous else { return }
        rootBackStack.append(previous)
        if rootBackStack.count > 25 {
            rootBackStack.removeFirst(rootBackStack.count - 25)
        }
        rootForwardStack.removeAll()
    }

    // MARK: - 打开

    /// 文件夹 → 打开该位置（模式不变）；文件 → 打开所在文件夹并在翻阅中定位；无同目录权限 → 只看这一个文件
    func open(_ rawURL: URL) {
        let url = FolderListing.normalized(rawURL.resolvingSymlinksInPath())
        searchText = ""
        singleFileNote = nil
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            if mode == .flick { mode = modeBeforeFlick }
            viewer.close()
            if let existing = browser, existing.root.path != url.path {
                pushRootHistory(existing)
            }
            browser = FolderBrowser(root: url)
            selectedIndex = 0
            refresh()
            watchSelected()
            return
        }
        let parent = url.deletingLastPathComponent()
        if FolderListing.isReadable(parent) {
            if let existing = browser, existing.root.path != parent.path {
                pushRootHistory(existing)
            }
            browser = FolderBrowser(root: parent)
            if !filter.kinds.contains(FileKind.of(url)) { filter.kinds.insert(FileKind.of(url)) }
            refresh()
            watchSelected()
            enterFlick(at: items.firstIndex { $0.url == url } ?? 0)
        } else {
            if let existing = browser {
                pushRootHistory(existing)
            }
            browser = nil
            watcher.stop()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            allItems = [BrowseItem(
                url: url, name: url.lastPathComponent, size: Int64(values?.fileSize ?? 0),
                mtime: values?.contentModificationDate ?? Date(), kind: FileKind.of(url), relativeDirectory: ""
            )]
            items = allItems
            singleFileNote = "⌘O 选择所在文件夹可浏览全部"
            enterFlick(at: 0)
        }
    }

    // MARK: - 左栏导航（委托 FolderBrowser，随后刷新主区）

    func select(_ folder: URL) {
        browser?.select(folder)
        folderChanged()
    }

    @discardableResult
    func enter(_ folder: URL) -> Bool {
        let entered = browser?.enter(folder) ?? false
        folderChanged()
        return entered
    }

    func goUp() {
        browser?.goUp()
        folderChanged()
    }

    @discardableResult
    func goBack() -> Bool {
        if browser?.goBack() == true {
            folderChanged()
            return true
        }
        guard let prev = rootBackStack.popLast() else { return false }
        if let current = browser {
            rootForwardStack.append(current)
        }
        browser = prev
        folderChanged()
        return true
    }

    @discardableResult
    func goForward() -> Bool {
        if browser?.goForward() == true {
            folderChanged()
            return true
        }
        guard let next = rootForwardStack.popLast() else { return false }
        if let current = browser {
            rootBackStack.append(current)
        }
        browser = next
        folderChanged()
        return true
    }

    /// 顶栏路径点击：跳到根位置之内的某一级
    func reveal(_ folder: URL) {
        browser?.reveal(folder)
        folderChanged()
    }

    /// J/K：下一个 / 上一个文件夹
    @discardableResult
    func nextFolder(_ delta: Int) -> Bool {
        guard browser?.moveSelection(delta) == true else { return false }
        let wasFlick = mode == .flick
        folderChanged()
        if wasFlick { enterFlick(at: 0) }
        return true
    }

    private func folderChanged() {
        searchText = ""
        selectedIndex = 0
        if mode == .flick {
            viewer.close()
            mode = modeBeforeFlick
        }
        refresh()
        watchSelected()
    }

    private func watchSelected() {
        guard let folder = browser?.selected else { watcher.stop(); return }
        watcher.watch(paths: [folder.path]) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: - 刷新

    /// 重算文件列表；翻阅中修剪队列（不补回已处理文件），筛选/排序变化时按新范围重建队列
    func refresh(rebuildFlickQueue: Bool = false) {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration += 1
        let gen = scanGeneration

        if let browser {
            browser.reloadSiblings()
            let target = browser.selected
            let unreadable = !FolderListing.isReadable(target)
            selectedFolderUnreadable = unreadable
            if unreadable {
                isScanning = false
                isTruncated = false
                allItems = []
                finalizeRefresh(rebuildFlickQueue: rebuildFlickQueue)
                return
            }

            if !filter.includeSubfolders {
                isScanning = false
                isTruncated = false
                allItems = FolderListing.items(in: target, filter: filter)
                finalizeRefresh(rebuildFlickQueue: rebuildFlickQueue)
                return
            }

            // 先同步给出本层直属文件（0ms 即时响应），再异步后台递归扫描子文件夹（不阻塞主线程）
            var shallowFilter = filter
            shallowFilter.includeSubfolders = false
            allItems = FolderListing.items(in: target, filter: shallowFilter)
            isTruncated = false
            isScanning = true
            finalizeRefresh(rebuildFlickQueue: rebuildFlickQueue)

            let currentFilter = filter
            let limit = Self.maxRecursiveItems
            scanTask = Task { [weak self] in
                let worker = Task.detached(priority: .userInitiated) {
                    FolderListing.items(in: target, filter: currentFilter, maxItems: limit + 1)
                }
                let scanned = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self, self.scanGeneration == gen else { return }
                self.isScanning = false
                if scanned.count > limit {
                    self.isTruncated = true
                    self.allItems = Array(scanned.prefix(limit))
                } else {
                    self.isTruncated = false
                    self.allItems = scanned
                }
                self.finalizeRefresh(rebuildFlickQueue: rebuildFlickQueue)
            }
        } else {
            selectedFolderUnreadable = false
            isScanning = false
            isTruncated = false
            finalizeRefresh(rebuildFlickQueue: rebuildFlickQueue)
        }
    }

    private func finalizeRefresh(rebuildFlickQueue: Bool) {
        applySearchResult()
        if mode == .flick, viewer.currentFile != nil || viewer.queueCompleted {
            if rebuildFlickQueue {
                rebuildQueue(anchor: viewer.currentFile)
            } else {
                viewer.prune(keeping: Set(allItems.map(\.url)))
            }
        }
        if searchMatches != nil { scheduleSearch() }
    }

    private func applySearchResult() {
        if let matches = searchMatches {
            items = allItems.filter { matches.contains($0.url) }
        } else {
            items = allItems
        }
        selectedIndex = items.isEmpty ? 0 : min(selectedIndex, items.count - 1)
    }

    // MARK: - 翻阅

    func enterFlick(at index: Int) {
        guard !items.isEmpty else {
            onCannotEnterFlick?()
            return
        }
        if mode != .flick { modeBeforeFlick = mode }
        flickZoom = 1
        selectedIndex = min(max(index, 0), items.count - 1)
        rebuildQueue(anchor: items[selectedIndex].url)
        mode = .flick
    }

    /// 撤销删除等需要「把文件放回队列」时，按当前列表重建（排除本次已保留的文件）
    func rebuildQueue(anchor: URL?) {
        let processed = processedFiles()
        let queue = items.map(\.url).filter { !processed.contains($0) || $0 == anchor }
        viewer.open(files: queue, anchor: anchor ?? queue.first ?? URL(fileURLWithPath: "/"), registry: registry, caches: caches)
        viewer.loops = filter.loop
    }

    func exitFlick() {
        guard mode == .flick else { return }
        if browser == nil {
            // 单文件模式：Esc 回到空态
            allItems = []
            items = []
            singleFileNote = nil
        } else if let current = viewer.currentFile, let index = items.firstIndex(where: { $0.url == current }) {
            selectedIndex = index
        }
        viewer.close()
        mode = modeBeforeFlick
    }

    func setMode(_ newMode: BrowseMode) {
        if newMode == .flick {
            enterFlick(at: selectedIndex)
        } else if mode == .flick {
            modeBeforeFlick = newMode
            exitFlick()
        } else {
            mode = newMode
        }
    }

    // MARK: - 缩放

    func adjustZoom(_ steps: Int) {
        if mode == .flick {
            flickZoom = min(max(flickZoom + CGFloat(steps) * Self.flickZoomStep, Self.flickZoomRange.lowerBound), Self.flickZoomRange.upperBound)
        } else {
            zoom = min(max(zoom + CGFloat(steps) * Self.zoomStep, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        }
    }

    /// ⌘+滚轮 / 触控板双指捏合连续无级缩放
    func adjustZoomContinuous(_ delta: CGFloat) {
        if mode == .flick {
            flickZoom = min(max(flickZoom + delta, Self.flickZoomRange.lowerBound), Self.flickZoomRange.upperBound)
        } else {
            zoom = min(max(zoom + delta, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        }
    }

    func resetZoom() {
        if mode == .flick {
            flickZoom = 1
        } else {
            zoom = 1
        }
    }

    // MARK: - 搜索（作用域 = 当前选中文件夹；去抖 250ms，新输入取消旧任务）

    private func scheduleSearch() {
        searchTask?.cancel()
        guard let query = InboxSearch.normalize(searchText) else {
            searchMatches = nil
            applySearchResult()
            return
        }
        let snapshot = allItems
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            let nameHits = InboxSearch.nameMatches(snapshot, query: query)
            self.searchMatches = nameHits
            self.applySearchResult()
            let candidates = InboxSearch.contentCandidates(snapshot, excluding: nameHits)
            guard !candidates.isEmpty else { return }
            let worker = Task.detached(priority: .userInitiated) {
                InboxSearch.contentMatches(candidates, query: query)
            }
            let contentHits = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            self.searchMatches = nameHits.union(contentHits)
            self.applySearchResult()
        }
    }
}
