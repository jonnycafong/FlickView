import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// WKWebView 池与加载服务：
/// - 每个 URL 一个实例，prepare 时离屏预加载（相邻各 1 个）
/// - Tab 切换后重新挂载复用同一实例，渲染状态（滚动位置/已渲染 SVG）不丢失
/// - HTML 用 loadFileURL + 同目录读访问范围（禁止 loadHTMLString 直载 file:// 内容）
@MainActor
final class WebViewService: NSObject {
    enum Kind: String {
        case markdown
        case html
        case code
    }

    /// 代码页待渲染内容（文本、highlight.js 语言名、是否截断）
    struct CodePayload {
        let text: String
        let language: String?
        let truncated: Bool
    }

    static let messageHandlerName = "flickview"

    private var webViews: [URL: WKWebView] = [:]
    private var kinds: [URL: Kind] = [:]
    private var markdownContent: [URL: String] = [:]
    private var codeContent: [URL: CodePayload] = [:]
    private var renderedHash: [URL: Int] = [:]
    private var loadFinished: Set<URL> = []
    private var renderDone: Set<URL> = []

    /// 1D 当前渲染主题（"dark" | "light"）——ThemeManager 经 applyTheme 广播
    var renderTheme: String = "dark"
    /// 1F-A 渲染内容点击翻页（JS 判定纯文本点击后上报；nil = 不接线）
    var onContentClick: ((String) -> Void)?
    /// 用户点击外链（http/https/mailto）：交给系统浏览器，由平台外壳注入（扩展内为 nil = 仅拦截）
    var onExternalLink: ((URL) -> Void)?

    var cachedURLs: [URL] { Array(webViews.keys) }

    // MARK: - 模板与 shim

    private var templateURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("MarkdownTemplate.html")
    }

    /// Trusted bundled templates allow script; user HTML is a static preview.
    static func makeConfiguration(allowsPageScript: Bool = true) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = allowsPageScript
        return configuration
    }

    /// Install an offline resource policy before showing any user HTML.
    /// WebKit's network process is needed even for local CSS; the rule blocks network loads.
    static func loadStaticHTML(_ url: URL, in webView: WKWebView) {
        let rules = #"[{"trigger":{"url-filter":"^http"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ws"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "FlickView.OfflineHTML.v1",
            encodedContentRuleList: rules
        ) { [weak webView] list, _ in
            guard let webView else { return }
            guard let list else {
                // Fail closed: don't render user HTML until the resource block is installed.
                webView.loadHTMLString("<p>无法启用离线预览。请切到源码视图。</p>", baseURL: nil)
                return
            }
            webView.configuration.userContentController.add(list)
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    /// Markdown 内容（2MB 上限；离屏缩略图与通读在后台读取）
    nonisolated static func markdownPayload(for url: URL) -> (text: String, truncated: Bool) {
        TextLoader.load(url)
    }

    // MARK: - 对 renderer 暴露的入口

    func prepareMarkdown(for url: URL) {
        guard webViews[url] == nil else { return }
        storeAndLoadMarkdown(url: url)
    }

    private func storeAndLoadMarkdown(url: URL) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            guard let self else { return }
            await MainActor.run {
                self.markdownContent[url] = content
                guard self.webViews[url] == nil else { return }
                _ = self.markdownWebView(for: url)
            }
        }
    }

    func markdownWebView(for url: URL) -> WKWebView {
        if markdownContent[url] == nil {
            markdownContent[url] = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        let webView = acquire(url: url, kind: .markdown)
        guard let content = markdownContent[url] else { return webView }
        if loadFinished.contains(url) {
            let hash = content.hashValue
            if renderedHash[url] != hash {
                renderedHash[url] = hash
                render(content: content, in: webView, for: url)
            }
            // 已渲染：直接复用（Tab 往返状态不丢）
        }
        return webView
    }

    func prepareCode(for url: URL) {
        guard webViews[url] == nil else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let payload = Self.codePayload(for: url)
            guard let self else { return }
            await MainActor.run {
                self.codeContent[url] = payload
                guard self.webViews[url] == nil else { return }
                _ = self.codeWebView(for: url)
            }
        }
    }

    func codeWebView(for url: URL) -> WKWebView {
        if codeContent[url] == nil {
            codeContent[url] = Self.codePayload(for: url)
        }
        return acquire(url: url, kind: .code)
    }

    /// 代码页的加载内容（JSON 的格式化文本也走这里，供缩略图复用）
    nonisolated static func codePayload(for url: URL) -> CodePayload {
        let loaded = TextLoader.load(url)
        return CodePayload(text: loaded.text, language: FileKind.highlightLanguage(for: url), truncated: loaded.truncated)
    }

    static var codeTemplateURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("CodeTemplate.html")
    }

    /// 代码模板渲染脚本（翻阅与离屏缩略图共用，保证两者一致）
    static func codeRenderScript(_ payload: CodePayload, theme: String) -> String {
        let text = (try? JSONEncoder().encode(payload.text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        let language = payload.language.map { "'\($0)'" } ?? "null"
        return "window.flickviewCode && window.flickviewCode.render(\(text), \(language), '\(theme)', \(payload.truncated))"
    }

    func prepareHTML(for url: URL) {
        if webViews[url] == nil {
            _ = htmlWebView(for: url)
        }
    }

    func htmlWebView(for url: URL) -> WKWebView {
        acquire(url: url, kind: .html)
    }

    // MARK: - WebView 池

    private func acquire(url: URL, kind: Kind) -> WKWebView {
        if let existing = webViews[url], kinds[url] == kind {
            return existing
        }
        let configuration = Self.makeConfiguration(allowsPageScript: kind != .html)
        let controller = configuration.userContentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        #if os(macOS)
        webView.underPageBackgroundColor = renderTheme == "light" ? NSColor.white : NSColor.black
        #else
        webView.underPageBackgroundColor = renderTheme == "light" ? UIColor.white : UIColor.black
        #endif
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #else
        // iOS 无 drawsBackground KVC 键（setValue 会抛 NSUnknownKeyException 崩溃），
        // 用 isOpaque=false + 透明背景实现同等的底层透明
        webView.isOpaque = false
        webView.backgroundColor = .clear
        #endif
        if kind != .html { controller.add(self, name: Self.messageHandlerName) }

        webViews[url] = webView
        kinds[url] = kind
        loadFinished.remove(url)
        renderDone.remove(url)
        renderedHash[url] = nil

        switch kind {
        case .markdown:
            if let template = templateURL, let root = Bundle.main.resourceURL {
                webView.loadFileURL(template, allowingReadAccessTo: root)
            }
        case .html:
            Self.loadStaticHTML(url, in: webView)
        case .code:
            if let template = Self.codeTemplateURL, let root = Bundle.main.resourceURL {
                webView.loadFileURL(template, allowingReadAccessTo: root)
            }
        }
        return webView
    }

    func evict(keeping: Set<URL>) {
        for (url, webView) in webViews where !keeping.contains(url) {
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            webViews[url] = nil
            kinds[url] = nil
            markdownContent[url] = nil
            codeContent[url] = nil
            renderedHash[url] = nil
            loadFinished.remove(url)
            renderDone.remove(url)
        }
    }

    /// 1D 主题统一入口：已打开文档即时切换（data-theme + highlight css 组 + Mermaid 重渲染），
    /// 之后新渲染的文档按此主题。HTML（用户自己的内容）不强改配色，仅底色跟随。
    func applyTheme(_ theme: String) {
        renderTheme = theme
        #if os(macOS)
        let underPage = theme == "light" ? NSColor.white : NSColor.black
        #else
        let underPage = theme == "light" ? UIColor.white : UIColor.black
        #endif
        for (url, webView) in webViews {
            webView.underPageBackgroundColor = underPage
            if kinds[url] == .code {
                webView.evaluateJavaScript("window.flickviewCode && window.flickviewCode.setTheme('\(theme)')", completionHandler: nil)
                continue
            }
            guard kinds[url] == .markdown else { continue }
            webView.evaluateJavaScript(
                "window.flickview && window.flickview.setTheme('\(theme)')",
                completionHandler: nil
            )
        }
    }

    private func render(content: String, in webView: WKWebView, for url: URL) {
        renderDone.remove(url)
        guard let data = try? JSONEncoder().encode(content),
              let literal = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript(
            "window.flickview && window.flickview.render(\(literal), '\(renderTheme)')"
        ) { _, error in
            if let error {
                NSLog("[flickview] render JS error for %@: %@", url.lastPathComponent, error.localizedDescription)
            }
        }
    }

    // MARK: - 自测辅助

    func instance(for url: URL) -> WKWebView? { webViews[url] }

    func evaluate(for url: URL, _ js: String) async -> Any? {
        guard let webView = webViews[url] else { return "NO_WEBVIEW" }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(js) { result, error in
                if let error {
                    continuation.resume(returning: "JS_ERROR: \(error.localizedDescription)")
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    func waitForRendered(for url: URL, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if renderDone.contains(url) { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return renderDone.contains(url)
    }

    func waitForDOM(_ js: String, for url: URL, timeout: TimeInterval) async -> Any? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let result = await evaluate(for: url, js), !(result is NSNull) {
                return result
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return await evaluate(for: url, js)
    }

    #if os(macOS)
    func snapshot(for url: URL) async -> NSImage? {
        guard let webView = webViews[url] else { return nil }
        // 等待挂载完成（SwiftUI 挂载可能滞后于 prepare 的离屏加载）
        let mountDeadline = Date().addingTimeInterval(3)
        while webView.superview == nil || webView.window == nil, Date() < mountDeadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        NSLog("[flickview] snapshot %@ bounds=%@ window=%d superview=%@", url.lastPathComponent,
              NSStringFromRect(webView.bounds), webView.window?.windowNumber ?? -1,
              webView.superview.map { String(describing: type(of: $0)) } ?? "nil")
        return await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
    #else
    func snapshot(for url: URL) async -> UIImage? {
        guard let webView = webViews[url] else { return nil }
        let mountDeadline = Date().addingTimeInterval(3)
        while webView.superview == nil || webView.window == nil, Date() < mountDeadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
    #endif

    /// iOS 触屏字号缩放（Markdown 渲染视图；HTML 页面字号由页面自身决定，不干预）
    func setTextScale(for url: URL, _ scale: CGFloat) {
        guard kinds[url] == .markdown, let webView = webViews[url] else { return }
        webView.evaluateJavaScript(
            "window.flickview && window.flickview.setFontScale(\(scale))",
            completionHandler: nil
        )
    }

    private func url(for webView: WKWebView) -> URL? {
        webViews.first { $0.value === webView }?.key
    }
}

extension WebViewService: WKNavigationDelegate {
    /// 导航安全边界：查看器页面不被导航走（外链交系统浏览器，其他本地文件拦截）
    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            let decision = WebNavigationPolicy.decide(
                target: navigationAction.request.url,
                current: webView.url,
                isUserLink: navigationAction.navigationType == .linkActivated,
                isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true
            )
            switch decision {
            case .allow:
                decisionHandler(.allow)
            case .cancel:
                decisionHandler(.cancel)
            case .openExternally(let url):
                decisionHandler(.cancel)
                self.onExternalLink?(url)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            guard let url = self.url(for: webView) else { return }
            self.loadFinished.insert(url)
            if self.kinds[url] == .markdown, let content = self.markdownContent[url] {
                self.render(content: content, in: webView, for: url)
            }
            if self.kinds[url] == .code, let payload = self.codeContent[url] {
                self.renderDone.remove(url)
                webView.evaluateJavaScript(Self.codeRenderScript(payload, theme: self.renderTheme), completionHandler: nil)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            NSLog("[flickview] navigation failed: %@", error.localizedDescription)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            NSLog("[flickview] provisional navigation failed: %@ (%@)", error.localizedDescription, webView.url?.absoluteString ?? "?")
        }
    }
}

extension WebViewService: WKScriptMessageHandler {
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String,
                  let webView = message.webView,
                  let url = self.url(for: webView) else { return }
            switch type {
            case "renderDone":
                self.renderDone.insert(url)
            case "contentClick":
                if let side = body["side"] as? String, let onContentClick = self.onContentClick {
                    onContentClick(side)
                }
            case "renderError":
                NSLog("[flickview] render error for %@: %@", url.lastPathComponent, body["message"] as? String ?? "?")
            default:
                break
            }
        }
    }
}
