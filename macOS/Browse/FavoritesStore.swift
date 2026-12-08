import Foundation

/// 收藏的位置（security-scoped bookmark 持久化；取代旧版「订阅」）
@MainActor
final class FavoritesStore: ObservableObject {
    struct Favorite: Codable, Identifiable, Equatable {
        let id: UUID
        let displayPath: String
        let bookmark: Data

        var displayName: String { (displayPath as NSString).lastPathComponent }
    }

    @Published private(set) var items: [Favorite] = []

    private let fileURL: URL
    private let legacySubscriptionsURL: URL
    private let defaults: UserDefaults
    /// 已开始访问作用域的 URL（app 生命周期内持有）
    private var accessing: [UUID: URL] = [:]

    init(fileURL: URL? = nil, legacySubscriptionsURL: URL? = nil, defaults: UserDefaults = .standard) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FlickView", isDirectory: true)
        self.fileURL = fileURL ?? support.appendingPathComponent("favorites.json")
        self.legacySubscriptionsURL = legacySubscriptionsURL ?? support.appendingPathComponent("subscriptions.json")
        self.defaults = defaults
        load()
    }

    private var migratedFlagKey: String { "favorites.migratedSubscriptions:\(fileURL.path)" }

    func contains(_ url: URL) -> Bool {
        let path = FolderListing.normalized(url).path
        return items.contains { $0.displayPath == path }
    }

    /// 已收藏返回 false（不产生重复项）
    @discardableResult
    func add(_ url: URL) -> Bool {
        let normalized = FolderListing.normalized(url)
        guard !contains(normalized) else { return false }
        let data = (try? normalized.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? normalized.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        guard let data else { return false }
        items.append(Favorite(id: UUID(), displayPath: normalized.path, bookmark: data))
        save()
        return true
    }

    func remove(id: UUID) {
        accessing.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        items.removeAll { $0.id == id }
        save()
    }

    func remove(_ url: URL) {
        let path = FolderListing.normalized(url).path
        if let item = items.first(where: { $0.displayPath == path }) { remove(id: item.id) }
    }

    /// 解析书签并开始访问作用域；失败返回 nil
    func resolve(_ favorite: Favorite) -> URL? {
        if let url = accessing[favorite.id] { return url }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: favorite.bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: favorite.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url else { return nil }
        if url.startAccessingSecurityScopedResource() {
            accessing[favorite.id] = url
        }
        if stale,
           let idx = items.firstIndex(where: { $0.id == favorite.id }),
           let fresh = (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
                ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) {
            items[idx] = Favorite(id: favorite.id, displayPath: url.standardizedFileURL.path, bookmark: fresh)
            save()
        }
        return url
    }

    /// 旧版订阅（subscriptions.json，{version, subscriptions} 或裸数组）一次性转为收藏
    func migrateLegacySubscriptionsIfNeeded() {
        guard !defaults.bool(forKey: migratedFlagKey) else { return }
        defer { defaults.set(true, forKey: migratedFlagKey) }
        guard let data = try? Data(contentsOf: legacySubscriptionsURL) else { return }
        struct Stored: Codable { let version: Int; let subscriptions: [Subscription] }
        let subscriptions = (try? JSONDecoder().decode(Stored.self, from: data).subscriptions)
            ?? (try? JSONDecoder().decode([Subscription].self, from: data)) ?? []
        for sub in subscriptions where !items.contains(where: { $0.displayPath == sub.displayPath }) {
            items.append(Favorite(id: UUID(), displayPath: sub.displayPath, bookmark: sub.bookmarkData))
        }
        save()
        AppModel.logEvidence("favorites migrated from subscriptions: \(subscriptions.count)")
    }

    /// 自测清理用
    func clearAll() {
        for url in accessing.values { url.stopAccessingSecurityScopedResource() }
        accessing.removeAll()
        items.removeAll()
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        items = (try? JSONDecoder().decode([Favorite].self, from: data)) ?? []
    }

    private func save() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
