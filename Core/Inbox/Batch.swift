import Foundation

/// 批次：同目录且 mtime 间隔 <10 分钟的文件组
struct Batch: Identifiable, Equatable {
    let id: String
    let directory: URL
    let fileURLs: [URL]
    /// 批次内最新 mtime（排序用，新批次在前）
    let latestMtime: Date
    let earliestMtime: Date

    var label: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let count = fileURLs.count
        if earliestMtime.timeIntervalSince(latestMtime) > -60 {
            return "\(directory.lastPathComponent) · \(formatter.string(from: latestMtime)) · \(count) 个"
        }
        return "\(directory.lastPathComponent) · \(formatter.string(from: earliestMtime))–\(formatter.string(from: latestMtime)) · \(count) 个"
    }
}

enum BatchClusterer {
    static let gapThreshold: TimeInterval = 10 * 60

    /// 按目录分组 → 组内按 mtime 升序切分（间隔超过 10 分钟断批）→ 新批次在前
    static func cluster(_ entries: [InboxEntry]) -> [Batch] {
        let byDirectory = Dictionary(grouping: entries) { $0.url.deletingLastPathComponent() }
        var batches: [Batch] = []
        for (directory, dirEntries) in byDirectory {
            let sorted = dirEntries.sorted { $0.mtime < $1.mtime }
            var current: [InboxEntry] = []
            for entry in sorted {
                if let last = current.last,
                   entry.mtime.timeIntervalSince(last.mtime) > gapThreshold {
                    batches.append(makeBatch(directory: directory, entries: current))
                    current = []
                }
                current.append(entry)
            }
            if !current.isEmpty {
                batches.append(makeBatch(directory: directory, entries: current))
            }
        }
        return batches.sorted { $0.latestMtime > $1.latestMtime }
    }

    private static func makeBatch(directory: URL, entries: [InboxEntry]) -> Batch {
        let mtimes = entries.map(\.mtime)
        return Batch(
            id: "\(directory.path)#\(entries.count)#\(Int(mtimes.max()?.timeIntervalSince1970 ?? 0))",
            directory: directory,
            fileURLs: entries.sorted { $0.mtime > $1.mtime }.map(\.url),
            latestMtime: mtimes.max() ?? Date(),
            earliestMtime: mtimes.min() ?? Date()
        )
    }

    /// 条目在批次序列中的批次下标（用于 J/K 跨批次跳转）
    static func batchIndex(of url: URL, in batches: [Batch]) -> Int? {
        batches.firstIndex { $0.fileURLs.contains(url) }
    }
}
