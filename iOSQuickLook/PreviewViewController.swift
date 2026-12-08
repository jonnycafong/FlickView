import QuickLook
import UIKit
import WebKit

/// 「文件」App 里预览 Markdown / HTML 时走 FlickView 的离线模板，而不是系统纯文本。
final class PreviewViewController: UIViewController, QLPreviewingController, WKNavigationDelegate {
    private var webView: WKWebView?
    private var markdownContent: String?
    private var pendingCompletion: ((Error?) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: PreviewViewController, _) in
            controller.renderMarkdown()
        }
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        switch url.pathExtension.lowercased() {
        case "html", "htm":
            let webView = mountWebView()
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            handler(nil)
        case "md", "markdown":
            guard let content = try? String(contentsOf: url, encoding: .utf8),
                  let resourceRoot = Bundle.main.resourceURL else {
                handler(CocoaError(.fileReadUnknown))
                return
            }
            markdownContent = content
            pendingCompletion = handler
            let template = resourceRoot.appendingPathComponent("MarkdownTemplate.html")
            mountWebView().loadFileURL(template, allowingReadAccessTo: resourceRoot)
        default:
            handler(CocoaError(.fileReadUnsupportedScheme))
        }
    }

    private func mountWebView() -> WKWebView {
        webView?.removeFromSuperview()
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(LocalFileSchemeHandler(), forURLScheme: LocalFileSchemeHandler.scheme)
        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        view.addSubview(webView)
        self.webView = webView
        return webView
    }

    private func renderMarkdown() {
        guard let webView, let content = markdownContent,
              let data = try? JSONEncoder().encode(content),
              let literal = String(data: data, encoding: .utf8) else { return }
        let theme = traitCollection.userInterfaceStyle == .light ? "light" : "dark"
        webView.evaluateJavaScript("window.flickview && window.flickview.render(\(literal), '\(theme)')") { [weak self] _, error in
            self?.finishPending(error)
        }
    }

    private func finishPending(_ error: Error?) {
        pendingCompletion?(error)
        pendingCompletion = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if markdownContent != nil { renderMarkdown() }
    }
}
