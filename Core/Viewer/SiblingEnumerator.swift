import Foundation

/// 同目录文件的沙箱访问状态（用于页脚提示与自测报告）
enum AccessState: String {
    case full
    case listingOnly
    case listingDenied

    var label: String {
        switch self {
        case .full: return "full"
        case .listingOnly: return "listing-only"
        case .listingDenied: return "listing-denied"
        }
    }

    static func userNote(for state: AccessState) -> String? {
        switch state {
        case .full: return nil
        case .listingOnly:
            return "沙箱限制：无法读取同目录其他文件的内容，⌘O 选择所在文件夹可启用翻页"
        case .listingDenied:
            return "沙箱限制：无法读取目录内容，⌘O 重新选择文件或文件夹"
        }
    }
}

/// 同目录同类文件枚举：
/// - 打开目录 → 目录内全部受支持文件
/// - 打开文件 → 同目录、由同一 renderer 处理的文件（即"同类"，md/markdown 归一类，png/jpg/jpeg 归一类）
@MainActor
struct SiblingEnumerator {
    let registry: RendererRegistry

    func siblings(of rawURL: URL) -> (files: [URL], access: AccessState) {
        let fileManager = FileManager.default
        // 1F：符号链接归一（/tmp → /private/tmp 等）——viewer 队列/WebView 池/缓存/裁决
        // 全部以同一拼写为键，否则 URL 相等性判断会重复插入或查不到实例
        let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
        let isDirectoryOpen = url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        let directory = isDirectoryOpen ? url : url.deletingLastPathComponent()

        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]
        ) else {
            let fallback: [URL] = isDirectoryOpen ? [] : [url]
            return (fallback, .listingDenied)
        }

        let regularFiles = items.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        .map { $0.resolvingSymlinksInPath().standardizedFileURL }

        var list: [URL]
        if isDirectoryOpen {
            list = regularFiles.filter { registry.isSupported($0) }
        } else if registry.isSupported(url) {
            let target = registry.renderer(for: url)
            list = regularFiles.filter {
                registry.renderer(for: $0) === target
            }
        } else {
            list = [url]
        }

        list.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        if list.isEmpty {
            let fallback: [URL] = isDirectoryOpen ? [] : [url]
            return (fallback, .listingDenied)
        }

        // 沙箱探测：单文件打开时，尝试读取一个兄弟文件内容，区分 full / listing-only
        var access = AccessState.full
        if !isDirectoryOpen, list.count > 1 {
            if let sibling = list.first(where: { $0 != url }),
               (try? Data(contentsOf: sibling, options: .alwaysMapped)) == nil {
                access = .listingOnly
            }
        }

        if !list.contains(url), !isDirectoryOpen {
            list.insert(url, at: min(0, list.count))
            list.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }

        return (list, access)
    }
}
