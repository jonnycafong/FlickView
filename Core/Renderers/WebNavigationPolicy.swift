import Foundation

/// WebView 导航与本地读取的安全边界（双端 + iOS 预览扩展共用）：
/// - 查看器里的页面不能被导航走：点击外链交给系统浏览器，点击其他本地文件一律拦截
/// - flickview-local:// 只允许读取「当前页面所在目录」之内的文件
enum WebNavigationDecision: Equatable {
    case allow
    case cancel
    case openExternally(URL)
}

enum WebNavigationPolicy {
    static let passThroughSchemes: Set<String> = ["about", "data", "blob", LocalFileSchemeHandler.scheme]
    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// - Parameters:
    ///   - target: 目标 URL
    ///   - current: 页面当前 URL（判定同文档锚点跳转）
    ///   - isUserLink: 用户点击链接触发
    ///   - isMainFrame: 目标为主框架（nil targetFrame = 新窗口，按主框架处理）
    static func decide(target: URL?, current: URL?, isUserLink: Bool, isMainFrame: Bool) -> WebNavigationDecision {
        guard let target, let scheme = target.scheme?.lowercased() else { return .cancel }
        if passThroughSchemes.contains(scheme) { return .allow }

        if scheme == "file" {
            // 首次加载与子框架/资源放行（读取范围已由 loadFileURL 的 allowingReadAccessTo 约束）；
            // 用户点击只允许同文档锚点，避免池化页面被导航到别的文件
            guard isUserLink else { return .allow }
            return isSameDocument(target, current) ? .allow : .cancel
        }

        if externalSchemes.contains(scheme) {
            if isUserLink { return .openExternally(target) }
            // Do not embed or automatically navigate to remote pages.
            return .cancel
        }
        return .cancel
    }

    static func isSameDocument(_ a: URL, _ b: URL?) -> Bool {
        guard let b else { return false }
        func strip(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.url?.standardizedFileURL.absoluteString ?? url.absoluteString
        }
        return strip(a) == strip(b)
    }

    /// flickview-local 读取范围：请求路径（解析符号链接与 ..）必须位于页面所在目录内
    static func isLocalReadAllowed(path: String, pageURL: URL?) -> Bool {
        guard let pageURL, pageURL.isFileURL else { return false }
        let root = pageURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let requested = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return requested.hasPrefix(prefix)
    }
}
