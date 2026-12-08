import SwiftUI

/// 代码与纯文本渲染：WKWebView + bundle 内 highlight.js（CodeTemplate.html），行号、diff 着色、2MB 截断
final class CodeRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .code, badge: "CODE", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        let service = caches.web
        return AnyView(
            WebViewHost(loader: { service.codeWebView(for: file) })
        )
    }

    override func prepare(for file: URL) {
        caches.web.prepareCode(for: file)
    }
}
