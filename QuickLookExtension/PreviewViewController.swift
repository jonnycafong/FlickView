import Cocoa
import Quartz
import WebKit

/// QuickLook 预览扩展（Finder 空格）：.md 走本 app 的 Markdown 渲染管线，.html 原样加载
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var webView: WKWebView?
    private var pendingContent: String?
    private var pendingCompletion: ((Error?) -> Void)?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root
    }

    func preparePreviewOfFile(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        let ext = url.pathExtension.lowercased()

        if ext == "html" || ext == "htm" {
            let wv = makeWebView(allowsPageScript: false)
            wv.navigationDelegate = self
            let rules = #"[{"trigger":{"url-filter":"^http"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ws"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp"},"action":{"type":"block"}}]"#
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "FlickView.OfflineHTML.v1",
                encodedContentRuleList: rules
            ) { list, _ in
                guard let list else {
                    completionHandler(URLError(.resourceUnavailable))
                    return
                }
                wv.configuration.userContentController.add(list)
                wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                completionHandler(nil)
            }
            return
        }

        if ext == "md" || ext == "markdown" {
            guard let template = Bundle.main.url(forResource: "MarkdownTemplate", withExtension: "html"),
                  let root = Bundle.main.resourceURL else {
                completionHandler(NSError(
                    domain: "com.jonnyca.flickview.quicklook", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "MarkdownTemplate.html missing from extension bundle"]
                ))
                return
            }
            let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let wv = makeWebView()
            wv.navigationDelegate = self
            pendingContent = content
            pendingCompletion = completionHandler
            wv.loadFileURL(template, allowingReadAccessTo: root)
            return
        }

        completionHandler(nil)
    }

    private func makeWebView(allowsPageScript: Bool = true) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = allowsPageScript
        let wv = WKWebView(frame: view.bounds, configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.underPageBackgroundColor = .windowBackgroundColor   // 跟随系统明暗
        wv.setValue(false, forKey: "drawsBackground")
        view.addSubview(wv)
        webView = wv
        return wv
    }
}

extension PreviewViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let content = pendingContent, let completion = pendingCompletion else { return }
        pendingContent = nil
        pendingCompletion = nil
        guard let data = try? JSONEncoder().encode(content),
              let literal = String(data: data, encoding: .utf8) else {
            completion(nil)
            return
        }
        // 模板接口名为 window.flickview（改名后旧的 window.cardflow 已不存在，曾致预览空白）；
        // 不传主题 → 模板按 prefers-color-scheme 跟随系统
        webView.evaluateJavaScript("window.flickview && window.flickview.render(\(literal))") { _, error in
            completion(error)
        }
    }

    /// 预览内不允许导航离开：用户点击只放行同文档锚点，其余拦截（扩展内不打开浏览器）
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if let scheme = navigationAction.request.url?.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            decisionHandler(.cancel)
            return
        }
        guard navigationAction.navigationType == .linkActivated else {
            decisionHandler(.allow)
            return
        }
        let target = navigationAction.request.url
        let sameDocument = target?.isFileURL == true
            && target?.path == webView.url?.path
            && target?.fragment != nil
        decisionHandler(sameDocument ? .allow : .cancel)
    }
}
