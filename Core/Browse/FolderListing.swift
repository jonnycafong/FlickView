import Foundation

/// 浏览模式下的一个文件
struct BrowseItem: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let name: String
    let size: Int64
    let mtime: Date
    let kind: FileKind
    /// 相对于选中文件夹的子目录（顶层为 ""，如 "sources" / "a/b"）
    let relativeDirectory: String
}

enum BrowseSort: String, CaseIterable, Codable {
    case name, modified, size, kind
}

struct BrowseFilter: Equatable, Codable {
    var kinds: Set<FileKind> = Set(FileKind.allCases)
    var includeSubfolders = false
    var loop = false
    var sort: BrowseSort = .name
}

/// 文件夹列举、排序、筛选、计数（纯文件系统读取，无 UI 状态）
enum FolderListing {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isRegularFileKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey,
    ]

    /// 条目属性；符号链接取其指向目标的属性（链接本身两者皆非）。返回值附带是否为链接
    private static func values(of url: URL) -> (values: URLResourceValues, isLink: Bool)? {
        guard let own = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        guard own.isSymbolicLink == true else { return (own, false) }
        guard let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Set(keys)) else { return nil }
        return (target, true)
    }
    private static let options: FileManager.DirectoryEnumerationOptions = [
        .skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants,
    ]

    /// 路径归一（去掉目录 URL 的尾斜杠，便于相等比较）
    static func normalized(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path)
    }

    private static func contents(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: options)) ?? []
    }

    private static func naturalOrder(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    /// 直接子目录：跳过隐藏与包（.app 等），自然排序；列举失败返回 []
    static func subfolders(of dir: URL) -> [URL] {
        contents(of: dir).filter { url in
            guard let values = values(of: url)?.values else { return false }
            return values.isDirectory == true && values.isPackage != true
        }
        .map(normalized)
        .sorted { naturalOrder($0.lastPathComponent, $1.lastPathComponent) }
    }

    static func isReadable(_ dir: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) != nil
    }

    /// 文件夹内的文件（includeSubfolders 时递归，按子目录分组，"" 组在前，组内按 sort；支持上限与取消）
    static func items(in dir: URL, filter: BrowseFilter, maxItems: Int = .max) -> [BrowseItem] {
        var groups: [String: [BrowseItem]] = [:]
        var count = 0
        collect(dir: normalized(dir), relative: "", filter: filter, maxItems: maxItems, count: &count, into: &groups)
        let order = groups.keys.sorted { a, b in
            if a.isEmpty != b.isEmpty { return a.isEmpty }
            return naturalOrder(a, b)
        }
        return order.flatMap { sorted(groups[$0] ?? [], by: filter.sort) }
    }

    private static let skippedRecursiveDirNames: Set<String> = [
        "node_modules", ".git", ".build", "DerivedData", "__pycache__", ".venv", "venv",
    ]

    private static func collect(
        dir: URL,
        relative: String,
        filter: BrowseFilter,
        maxItems: Int,
        count: inout Int,
        into groups: inout [String: [BrowseItem]]
    ) {
        guard count < maxItems, !Task.isCancelled else { return }
        for url in contents(of: dir) {
            guard count < maxItems, !Task.isCancelled else { return }
            guard let (values, isLink) = values(of: url) else { continue }
            if values.isDirectory == true {
                // 不沿符号链接递归（避免链接成环与越出根位置）；跳过超大依赖目录防卡顿
                let name = url.lastPathComponent
                guard filter.includeSubfolders, values.isPackage != true, !isLink,
                      !skippedRecursiveDirNames.contains(name) else { continue }
                collect(
                    dir: normalized(url),
                    relative: relative.isEmpty ? name : "\(relative)/\(name)",
                    filter: filter,
                    maxItems: maxItems,
                    count: &count,
                    into: &groups
                )
                continue
            }
            guard values.isRegularFile == true else { continue }
            let kind = FileKind.of(url)
            guard filter.kinds.contains(kind) else { continue }
            groups[relative, default: []].append(BrowseItem(
                url: normalized(url),
                name: url.lastPathComponent,
                size: Int64(values.fileSize ?? 0),
                mtime: values.contentModificationDate ?? .distantPast,
                kind: kind,
                relativeDirectory: relative
            ))
            count += 1
        }
    }

    static func sorted(_ items: [BrowseItem], by sort: BrowseSort) -> [BrowseItem] {
        switch sort {
        case .name:
            return items.sorted { naturalOrder($0.name, $1.name) }
        case .modified:
            return items.sorted { $0.mtime > $1.mtime }
        case .size:
            return items.sorted { $0.size > $1.size }
        case .kind:
            let rank = Dictionary(uniqueKeysWithValues: FileKind.allCases.enumerated().map { ($1, $0) })
            return items.sorted {
                rank[$0.kind]! != rank[$1.kind]! ? rank[$0.kind]! < rank[$1.kind]! : naturalOrder($0.name, $1.name)
            }
        }
    }

    /// 递归常规文件数，达到 limit 立即返回 limit
    static func fileCount(in dir: URL, limit: Int = 10_000) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                count += 1
                if count >= limit { return limit }
            }
        }
        return count
    }
}

/// 搜索的 BrowseItem 版本（代码文件也参与全文搜索）
extension InboxSearch {
    static let contentKinds: Set<FileKind> = [.markdown, .html, .json, .code, .document]

    static func nameMatches(_ items: [BrowseItem], query: String) -> Set<URL> {
        Set(items.filter { $0.name.lowercased().contains(query) }.map(\.url))
    }

    static func contentCandidates(_ items: [BrowseItem], excluding: Set<URL>) -> [BrowseItem] {
        items.filter { contentKinds.contains($0.kind) && $0.size <= maxContentBytes && !excluding.contains($0.url) }
    }

    static func contentMatches(_ candidates: [BrowseItem], query: String) -> Set<URL> {
        var hits = Set<URL>()
        for item in candidates {
            if Task.isCancelled { break }
            let text: String?
            if item.kind == .document {
                text = DocumentLoader.plainText(at: item.url)
            } else {
                text = try? String(contentsOf: item.url, encoding: .utf8)
            }
            guard let text else { continue }
            if text.lowercased().contains(query) { hits.insert(item.url) }
        }
        return hits
    }
}
