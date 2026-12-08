import SwiftUI

/// HTML 渲染：loadFileURL + 同目录读访问范围，保证本地 CSS/JS 与 fetch 生效
final class HTMLRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .html, badge: "HTML", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        let service = caches.web
        return AnyView(
            WebViewHost(loader: { service.htmlWebView(for: file) })
        )
    }

    override func prepare(for file: URL) {
        caches.web.prepareHTML(for: file)
    }
}
