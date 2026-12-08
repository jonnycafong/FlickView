import Foundation
import AppKit

/// 1D-C 最近打开：≤10 项，持久化，重启保留
/// 每项存 security-scoped bookmark——沙箱下重启后点击才能免授权重开
@MainActor
final class RecentStore: ObservableObject {
    struct RecentItem: Codable, Identifiable {
        let id: UUID
        let displayPath: String
        let bookmark: Data
        let addedAt: Date

        var displayName: String { (displayPath as NSString).lastPathComponent }
    }

    @Published private(set) var items: [RecentItem] = []

    static let maxItems = 10
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.fileURL = support.appendingPathComponent("FlickView/recents.json")
        }
        load()
    }

    /// 打开成功后记录（去重、最新在前、截断 10 项）
    func record(_ url: URL) {
        let path = url.standardizedFileURL.path
        items.removeAll { $0.displayPath == path }
        do {
            let data: Data
            do {
                data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            items.insert(
                RecentItem(id: UUID(), displayPath: path, bookmark: data, addedAt: Date()),
                at: 0
            )
            if items.count > Self.maxItems {
                items.removeLast(items.count - Self.maxItems)
            }
            save()
            AppModel.logEvidence("recent recorded \(url.lastPathComponent) total=\(items.count)")
        } catch {
            AppModel.logEvidence("recent record FAILED \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// 点击最近项：解析书签 → 可访问的 URL；解析失败移除该项并返回 nil
    func resolve(_ item: RecentItem) -> URL? {
        var isStale = false
        // 容器内测试路径的普通书签用无作用域解析；用户路径的书签带 scope
        let options: URL.BookmarkResolutionOptions = item.displayPath.contains("com.jonnyca.flickview") ? [] : [.withSecurityScope]
        guard let url = try? URL(
            resolvingBookmarkData: item.bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale
        ) else {
            remove(item)
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        if isStale { record(url) }
        return url
    }

    func remove(_ item: RecentItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    // MARK: - 持久化

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        items = (try? JSONDecoder().decode([RecentItem].self, from: data)) ?? []
    }

    private func save() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}