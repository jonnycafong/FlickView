import AppKit
import Foundation

/// 1C 裁决引擎：⌫ 废纸篓 / R 原地重命名 / ⭐S 复制到 Kept
/// 文件操作与 UI 提示分离——rename 输入由 NSAlert 收集后调 perform 系列方法（自测可直接调用）
@MainActor
final class VerdictEngine: ObservableObject {
    /// ~/Kept 的 security-scoped bookmark（首次 ⭐ 时经面板授权一次）
    let keptStore = KeptStore()
    weak var viewer: ViewerModel?
    var onInboxChanged: (() -> Void)?
    /// 本次会话保留过的原文件（卡片显示「★ 已保留」；重建翻阅队列时排除）
    @Published private(set) var keptOriginals: Set<URL> = []
    /// 最近一次移入废纸篓（撤销用）
    private(set) var lastTrash: (original: URL, trashed: URL, at: Date)?

    init(viewer: ViewerModel? = nil) {
        self.viewer = viewer
    }

    // MARK: - ⌫ 移入废纸篓

    /// NSWorkspace.recycle：系统废纸篓，Finder 可撤销。需 read-write 授权范围。
    func trash(_ url: URL) async -> Bool {
        do {
            let trashed = try await NSWorkspace.shared.recycle([url])
            AppModel.logEvidence("verdict trash OK \(url.lastPathComponent) -> \(trashed.values.first?.path ?? "?")")
            if let destination = trashed[url] ?? trashed.values.first {
                lastTrash = (url, destination, Date())
            }
            await finishVerdict(url, hint: .trashed)
            return true
        } catch {
            AppModel.logEvidence("verdict trash FAILED \(url.lastPathComponent): \(error.localizedDescription)")
            await flash(.trashFailed)
            return false
        }
    }

    // MARK: - R 原地重命名

    func rename(_ url: URL, to newName: String) async -> Bool {
        guard let name = FileNaming.fileName(fromInput: newName, originalExtension: url.pathExtension) else {
            await flash(.renameFailed)
            return false
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard target.lastPathComponent != url.lastPathComponent else { return false }  // 未改名：静默
        do {
            try FileManager.default.moveItem(at: url, to: target)   // 目标已存在会抛错，不覆盖
            AppModel.logEvidence("verdict rename OK \(url.lastPathComponent) -> \(target.lastPathComponent)")
            viewer?.noteRenamed(url, newURL: target)
            await finishVerdict(url, hint: .renamed, removeFromQueue: false, replacement: target)
            onInboxChanged?()
            return true
        } catch {
            AppModel.logEvidence("verdict rename FAILED \(url.lastPathComponent): \(error.localizedDescription)")
            await flash(.renameFailed)
            return false
        }
    }

    // MARK: - ⭐/S 复制到 Kept

    var keptReady: Bool { keptStore.resolvedURL != nil }

    /// 复制到 Kept（重命名输入已由 UI 收集；为空沿用原文件名）。
    /// Kept 内重名自动编号（「a 2.md」），不覆盖之前保留的文件
    func keep(_ url: URL, as finalName: String) async -> Bool {
        guard let keptDir = keptStore.resolvedURL else {
            await flash(.keepFailed)
            return false
        }
        let name = FileNaming.fileName(fromInput: finalName, originalExtension: url.pathExtension)
            ?? url.lastPathComponent
        let target = FileNaming.uniqueURL(for: name, in: keptDir)
        do {
            try FileManager.default.copyItem(at: url, to: target)
            keptOriginals.insert(url)
            AppModel.logEvidence("verdict keep OK \(url.lastPathComponent) -> \(target.path)")
            await finishVerdict(url, hint: .kept)
            return true
        } catch {
            AppModel.logEvidence("verdict keep FAILED \(url.lastPathComponent): \(error.localizedDescription)")
            await flash(.keepFailed)
            return false
        }
    }

    // MARK: - 撤销删除

    /// 把最近一次移入废纸篓的文件移回原位；原位置已有同名文件则失败（调用方提示「请在废纸篓中恢复」）
    func undoLastTrash() async -> Bool {
        guard let record = lastTrash else { return false }
        guard !FileManager.default.fileExists(atPath: record.original.path) else { return false }
        do {
            try FileManager.default.moveItem(at: record.trashed, to: record.original)
            lastTrash = nil
            AppModel.logEvidence("verdict undo trash OK \(record.original.lastPathComponent)")
            onInboxChanged?()
            return true
        } catch {
            AppModel.logEvidence("verdict undo trash FAILED \(record.original.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - 私有

    /// 裁决落盘后从队列移除并自动前进；rename 不移除（原文件还在，只换 URL）
    private func finishVerdict(
        _ url: URL, hint: EdgeHintKind, removeFromQueue: Bool = true, replacement: URL? = nil
    ) async {
        guard let viewer else { return }
        if removeFromQueue {
            viewer.removeAndAdvance(url)
        }
        viewer.flashEdgeHint(hint)
        onInboxChanged?()
    }

    private func flash(_ hint: EdgeHintKind) async {
        viewer?.flashEdgeHint(hint)
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
}

/// ~/Kept（或用户指定的 Kept 位置）security-scoped bookmark 持久化
@MainActor
final class KeptStore {
    private(set) var resolvedURL: URL?
    private var bookmarkData: Data?
    private var accessToken: Bool = false

    private var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("FlickView/kept.json")
    }

    init() {
        load()
    }

    var isConfigured: Bool { bookmarkData != nil }

    /// 面板选择（首次 ⭐ 或书签失效时调用；面板默认停在用户主目录，引导创建/选择 Kept）
    func configure(with directory: URL) -> Bool {
        do {
            var scoped = true
            let data: Data
            do {
                data = try directory.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                scoped = false
                data = try directory.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            bookmarkData = data
            resolvedURL = directory
            accessToken = directory.startAccessingSecurityScopedResource()
            save(scoped: scoped)
            AppModel.logEvidence("keptStore configured \(directory.path) scoped=\(scoped)")
            return true
        } catch {
            AppModel.logEvidence("keptStore configure FAILED: \(error.localizedDescription)")
            return false
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        struct Stored: Codable { let bookmark: Data; let scoped: Bool }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        bookmarkData = stored.bookmark
        var isStale = false
        if let url = try? URL(
            resolvingBookmarkData: stored.bookmark,
            options: stored.scoped ? [.withSecurityScope] : [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = url
            accessToken = url.startAccessingSecurityScopedResource()
            if isStale, let fresh = try? url.bookmarkData(options: stored.scoped ? [.withSecurityScope] : [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarkData = fresh
                save(scoped: stored.scoped)
            }
        }
    }

    private func save(scoped: Bool) {
        struct Stored: Codable { let bookmark: Data; let scoped: Bool }
        guard let bookmarkData else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Stored(bookmark: bookmarkData, scoped: scoped)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}