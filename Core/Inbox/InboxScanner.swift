import Foundation

/// 收件箱扫描、批次标注与搜索——双端共用（平台外壳只负责「扫哪些目录、何时扫」）
enum InboxScanner {
    /// 顶层枚举目录内的常规文件（非递归，跳过隐藏文件与包内容）
    static func scan(directory: URL, badgeMap: [String: String]) -> [InboxEntry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]
        ) else { return [] }

        return items.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { return nil }
            return InboxEntry(
                url: url,
                name: url.lastPathComponent,
                size: Int64(values?.fileSize ?? 0),
                mtime: values?.contentModificationDate ?? .distantPast,
                badge: badgeMap[url.pathExtension.lowercased()] ?? "EXT"
            )
        }
    }

    /// 时间倒序 + 批次聚类 + 写回批次标签
    static func organize(_ collected: [InboxEntry]) -> (entries: [InboxEntry], batches: [Batch]) {
        let sorted = collected.sorted { $0.mtime > $1.mtime }
        let batches = BatchClusterer.cluster(sorted)
        var labels: [URL: String] = [:]
        for (index, batch) in batches.enumerated() {
            for url in batch.fileURLs {
                labels[url] = "批 \(index + 1) · \(batch.label)"
            }
        }
        let labelled = sorted.map { entry -> InboxEntry in
            var e = entry
            e.batchLabel = labels[entry.url] ?? ""
            return e
        }
        return (labelled, batches)
    }

    /// 过滤/搜索后的可见批次（批次顺序与组内顺序不变）
    static func visibleBatches(_ batches: [Batch], visible: Set<URL>) -> [Batch] {
        batches.compactMap { batch in
            let urls = batch.fileURLs.filter { visible.contains($0) }
            guard !urls.isEmpty else { return nil }
            return Batch(
                id: batch.id, directory: batch.directory, fileURLs: urls,
                latestMtime: batch.latestMtime, earliestMtime: batch.earliestMtime
            )
        }
    }
}

/// 搜索：文件名即时命中 + 文本类全文（后台调用，纯文件 IO）
enum InboxSearch {
    /// 参与全文扫描的徽标（图片不扫）与单文件上限
    static let contentBadges: Set<String> = ["MD", "HTML", "JSON", "EXT"]
    static let maxContentBytes: Int64 = 2_000_000

    /// 规范化搜索词；空白返回 nil（= 不在搜索）
    static func normalize(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    static func nameMatches(_ entries: [InboxEntry], query: String) -> Set<URL> {
        Set(entries.filter { $0.name.lowercased().contains(query) }.map(\.url))
    }

    static func contentCandidates(_ entries: [InboxEntry], excluding: Set<URL>) -> [InboxEntry] {
        entries.filter {
            contentBadges.contains($0.badge) && $0.size <= maxContentBytes && !excluding.contains($0.url)
        }
    }

    /// 全文命中（同步读文件；调用方放到后台任务，可被取消）
    static func contentMatches(_ candidates: [InboxEntry], query: String) -> Set<URL> {
        var hits = Set<URL>()
        for entry in candidates {
            if Task.isCancelled { break }
            guard let text = try? String(contentsOf: entry.url, encoding: .utf8) else { continue }
            if text.lowercased().contains(query) {
                hits.insert(entry.url)
            }
        }
        return hits
    }
}
