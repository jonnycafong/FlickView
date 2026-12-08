// 自测/诊断 harness：仅 Debug 或 Scripts/build.sh（-D FLICKVIEW_SELFTEST）编译，分发版不含
#if DEBUG || FLICKVIEW_SELFTEST
import Foundation

/// 收藏两阶段重启自测（取代 1B InboxSelfTest）：
/// phase1 添加收藏 → 写结果退出；phase2 冷启动 → 收藏仍在且书签可解析、目录可读
@MainActor
enum FavoritesSelfTest {
    static func run(phase: String, fixtureDir: URL, model: AppModel) async {
        let out = model.selfTestOutputDirectory
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        try? "# 收藏测试\n".write(to: fixtureDir.appendingPathComponent("fav.md"), atomically: true, encoding: .utf8)
        let store = FavoritesStore(
            fileURL: out.appendingPathComponent("favorites-restart.json"),
            legacySubscriptionsURL: out.appendingPathComponent("no-legacy.json"),
            defaults: UserDefaults(suiteName: "flickview.selftest.favorites") ?? .standard
        )
        var result: [String: Any] = ["phase": phase]
        if phase == "phase1" {
            store.clearAll()
            result["added"] = store.add(fixtureDir)
            result["count"] = store.items.count
        } else {
            result["count"] = store.items.count
            if let first = store.items.first, let url = store.resolve(first) {
                result["resolved"] = url.path
                result["readable"] = FolderListing.isReadable(url)
                model.handleDroppedURL(url)
                result["opened"] = model.browse.browser?.root.path == FolderListing.normalized(url).path
                result["items"] = model.browse.items.count
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("favorites-\(phase).json"))
        }
        AppModel.logEvidence("favorites selftest \(phase) \(result)")
    }
}
#endif
