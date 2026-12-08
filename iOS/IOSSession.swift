import SwiftUI
import UniformTypeIdentifiers

/// iOS 浏览会话。文件夹授权用安全范围书签；没有 FSEvents，改为打开时枚举、下拉刷新，以及分享扩展回前台吸收。
/// 本文件与 iOS 外壳在 Grok Build 中编写（2026-12-08）。macOS 内核与更早切片不在这次改写里。
@MainActor
final class IOSSession: ObservableObject {
    static let appGroupID = "group.com.jonnyca.flickview"

    let theme = ThemeManager()
    let caches = RenderCaches()
    let registry: RendererRegistry
    let viewer = ViewerModel()
    let thumbnails = ThumbnailService(generator: DefaultThumbnailGenerator())

    @Published private(set) var locations: [IOSLocation] = []
    @Published private(set) var browser: FolderBrowser?
    @Published private(set) var items: [BrowseItem] = []
    @Published var mode: IOSBrowseMode = .grid
    @Published var filter = BrowseFilter()
    @Published var searchText = ""
    @Published var showingFlick = false
    @Published var unreadable = false
    @Published var isLoading = false
    @Published var status: String?
    @Published private(set) var keptPaths: Set<String> = []
    @Published private(set) var hiddenPaths: Set<String> = []

    private var reloadGeneration = 0
    private var heldScopes: [URL] = []
    /// 模拟器验收：示例目录读完后直接打开第一篇 Markdown。
    var openFirstMarkdownAfterLoad = false

    private enum Keys {
        static let bookmarks = "ios.folderBookmarks"
        static let hidden = "ios.hiddenPaths"
        static let kept = "ios.keptPaths"
    }

    init() {
        registry = RendererRegistry.standard(caches: caches)
        filter.includeSubfolders = true
        hiddenPaths = Set(UserDefaults.standard.stringArray(forKey: Keys.hidden) ?? [])
        keptPaths = Set(UserDefaults.standard.stringArray(forKey: Keys.kept) ?? [])
        viewer.loops = false
    }

    var currentFolderTitle: String {
        browser?.selected.lastPathComponent ?? "FlickView"
    }

    var subfolders: [URL] { browser?.siblings ?? [] }

    var displayedItems: [BrowseItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        return items.filter { $0.name.lowercased().contains(query) }
    }

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: - 打开

    func restore() {
        guard locations.isEmpty, browser == nil else { return }
        for data in UserDefaults.standard.array(forKey: Keys.bookmarks) as? [Data] ?? [] {
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else { continue }
            hold(url)
            remember(url, title: url.lastPathComponent, persisted: true)
        }
        if browser == nil, let first = locations.first {
            adopt(first.url)
        }
    }

    func importFolder(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            status = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            guard hold(url) else {
                status = "没有拿到这个文件夹的访问权限"
                return
            }
            if let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                var stored = UserDefaults.standard.array(forKey: Keys.bookmarks) as? [Data] ?? []
                stored.append(data)
                UserDefaults.standard.set(stored, forKey: Keys.bookmarks)
            } else {
                status = "这次可以打开，但系统没有允许记住授权"
            }
            remember(url, title: url.lastPathComponent, persisted: true)
            adopt(url)
        }
    }

    func openIncoming(_ url: URL) {
        _ = hold(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            status = "打不开这个文件"
            return
        }
        if isDirectory.boolValue {
            remember(url, title: url.lastPathComponent, persisted: false)
            adopt(url)
            return
        }
        let parent = url.deletingLastPathComponent()
        if FolderListing.isReadable(parent) {
            remember(parent, title: parent.lastPathComponent, persisted: false)
            adopt(parent)
            let item = BrowseItem(
                url: url, name: url.lastPathComponent, size: 0, mtime: .distantPast,
                kind: FileKind.of(url), relativeDirectory: ""
            )
            openFlick(at: item, within: displayedItems.isEmpty ? [item] : displayedItems)
        } else {
            copyIntoInbox(url)
        }
    }

    /// 把安装包里的示例拷进「文件」可见的文档目录，方便没有授权文件夹时走通翻阅。
    func openSamples() {
        let dest = documentsURL.appendingPathComponent("Samples", isDirectory: true)
        let source = bundledSamplesURL()
        guard let source else {
            status = "安装包里没有示例文件"
            return
        }
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                let target = dest.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) { continue }
                try FileManager.default.copyItem(at: file, to: target)
            }
        } catch {
            status = "示例复制失败：\(error.localizedDescription)"
            return
        }
        remember(dest, title: "示例", persisted: false)
        adopt(dest)
    }

    func absorbShareInbox() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) else {
            return
        }
        let staging = container.appendingPathComponent("ShareInbox", isDirectory: true)
        guard let incoming = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil),
              !incoming.isEmpty else { return }
        let inbox = documentsURL.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        var moved = 0
        for file in incoming {
            let target = FileNaming.uniqueURL(for: file.lastPathComponent, in: inbox)
            if (try? FileManager.default.moveItem(at: file, to: target)) != nil {
                moved += 1
            }
        }
        guard moved > 0 else { return }
        status = "已从分享导入 \(moved) 个文件"
        remember(inbox, title: "导入", persisted: false)
        adopt(inbox)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func selectLocation(_ location: IOSLocation) {
        adopt(location.url)
    }

    func closeFolder() {
        browser = nil
        items = []
        unreadable = false
        showingFlick = false
        viewer.close()
    }

    func selectSubfolder(_ url: URL) {
        browser?.select(url)
        Task { await reload() }
    }

    func enterSubfolder(_ url: URL) {
        _ = browser?.enter(url)
        Task { await reload() }
    }

    func goUp() {
        _ = browser?.goUp()
        Task { await reload() }
    }

    var canGoUp: Bool { browser?.canGoUp ?? false }

    func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        guard let dir = browser?.selected else {
            items = []
            unreadable = false
            return
        }
        let filter = filter
        let hidden = hiddenPaths
        isLoading = true
        let listed = await Task.detached(priority: .userInitiated) {
            FolderListing.items(in: dir, filter: filter, maxItems: 2_000)
        }.value
        guard generation == reloadGeneration else { return }
        items = listed.filter { !hidden.contains($0.url.path) }
        unreadable = items.isEmpty && !FolderListing.isReadable(dir)
        isLoading = false
        if openFirstMarkdownAfterLoad, let first = items.first(where: { $0.kind == .markdown }) {
            openFirstMarkdownAfterLoad = false
            openFlick(at: first)
        }
        if showingFlick {
            viewer.prune(keeping: Set(items.map(\.url)))
        }
    }

    func openFlick(at item: BrowseItem) {
        openFlick(at: item, within: displayedItems)
    }

    func closeFlick() {
        showingFlick = false
        viewer.close()
    }

    // MARK: - 裁决

    func keepCurrent() async {
        guard let url = viewer.currentFile else { return }
        let keptDir = documentsURL.appendingPathComponent("Kept", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: keptDir, withIntermediateDirectories: true)
            let target = FileNaming.uniqueURL(for: url.lastPathComponent, in: keptDir)
            try FileManager.default.copyItem(at: url, to: target)
            keptPaths.insert(url.path)
            UserDefaults.standard.set(Array(keptPaths), forKey: Keys.kept)
            viewer.removeAndAdvance(url)
            viewer.flashEdgeHint(.kept)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await reload()
        } catch {
            viewer.flashEdgeHint(.keepFailed)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    /// 文档目录里的副本移入 Trash；授权文件夹里的原文件不删除，只从列表隐藏。
    func discardCurrent() async {
        guard let url = viewer.currentFile else { return }
        let inContainer = url.path.hasPrefix(documentsURL.path)
        if inContainer {
            let trash = documentsURL.appendingPathComponent("Trash", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                let target = FileNaming.uniqueURL(for: url.lastPathComponent, in: trash)
                try FileManager.default.moveItem(at: url, to: target)
                viewer.removeAndAdvance(url)
                viewer.flashEdgeHint(.trashed)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                viewer.flashEdgeHint(.trashFailed)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
        } else {
            hiddenPaths.insert(url.path)
            UserDefaults.standard.set(Array(hiddenPaths), forKey: Keys.hidden)
            viewer.removeAndAdvance(url)
            viewer.flashEdgeHint(.hidden)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        await reload()
    }

    func renameCurrent(to raw: String) async {
        guard let url = viewer.currentFile else { return }
        guard let name = FileNaming.fileName(fromInput: raw, originalExtension: url.pathExtension) else {
            viewer.flashEdgeHint(.renameFailed)
            return
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard target.lastPathComponent != url.lastPathComponent else { return }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            viewer.noteRenamed(url, newURL: target)
            viewer.flashEdgeHint(.renamed)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await reload()
        } catch {
            viewer.flashEdgeHint(.renameFailed)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    func applyTheme(_ scheme: ColorScheme) {
        caches.web.applyTheme(theme.resolvedRenderTheme(matching: scheme))
    }

    // MARK: - 私有

    private func openFlick(at item: BrowseItem, within source: [BrowseItem]) {
        let urls = source.map(\.url)
        let files = urls.contains(item.url) ? urls : [item.url]
        viewer.open(files: files, anchor: item.url, registry: registry, caches: caches)
        showingFlick = true
    }

    private func adopt(_ url: URL) {
        browser = FolderBrowser(root: url, lockToRoot: true)
        searchText = ""
        Task { await reload() }
    }

    private func remember(_ url: URL, title: String, persisted: Bool) {
        let location = IOSLocation(id: url.path, title: title, url: url, persisted: persisted)
        if let index = locations.firstIndex(where: { $0.id == location.id }) {
            locations[index] = location
        } else {
            locations.append(location)
        }
    }

    @discardableResult
    private func hold(_ url: URL) -> Bool {
        let started = url.startAccessingSecurityScopedResource()
        if started { heldScopes.append(url) }
        return started || FolderListing.isReadable(url) || FileManager.default.fileExists(atPath: url.path)
    }

    private func bundledSamplesURL() -> URL? {
        if let folder = Bundle.main.url(forResource: "Samples", withExtension: nil),
           (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.isEmpty == false {
            return folder
        }
        if let nested = Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: "Samples")?.first {
            return nested.deletingLastPathComponent()
        }
        let names = ["01-intro.md", "03-formulas.md", "page.html", "style.css", "data.json", "sample.json"]
        let files = names.compactMap { name -> URL? in
            let url = URL(fileURLWithPath: name)
            return Bundle.main.url(
                forResource: url.deletingPathExtension().lastPathComponent,
                withExtension: url.pathExtension
            )
        }
        guard !files.isEmpty else { return nil }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("FlickView-Samples", isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for file in files {
            let target = staging.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.copyItem(at: file, to: target)
        }
        return staging
    }

    private func copyIntoInbox(_ url: URL) {
        let inbox = documentsURL.appendingPathComponent("Inbox", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let target = FileNaming.uniqueURL(for: url.lastPathComponent, in: inbox)
            try FileManager.default.copyItem(at: url, to: target)
            remember(inbox, title: "导入", persisted: false)
            adopt(inbox)
        } catch {
            status = "无法把文件复制进 FlickView"
        }
    }
}

struct IOSLocation: Identifiable, Equatable {
    let id: String
    var title: String
    var url: URL
    var persisted: Bool
}

enum IOSBrowseMode: String, CaseIterable, Identifiable {
    case flick, grid, masonry, read

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flick: return "翻阅"
        case .grid: return "网格"
        case .masonry: return "瀑布流"
        case .read: return "通读"
        }
    }

    var symbol: String {
        switch self {
        case .flick: return "rectangle.portrait.on.rectangle.portrait"
        case .grid: return "square.grid.2x2"
        case .masonry: return "rectangle.split.3x1"
        case .read: return "text.justify.leading"
        }
    }
}
