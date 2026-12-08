import SwiftUI

/// Markdown 渲染：WKWebView + bundle 内 marked/highlight.js/KaTeX/Mermaid，全离线
final class MarkdownRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .markdown, badge: "MD", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        let service = caches.web
        return AnyView(
            WebViewHost(loader: { service.markdownWebView(for: file) })
        )
    }

    override func prepare(for file: URL) {
        caches.web.prepareMarkdown(for: file)
    }
}
