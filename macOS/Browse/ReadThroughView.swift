import PDFKit
import SwiftUI
import WebKit

/// 通读的高度上限：内层 WebView 把滚轮交给外层，超过上限的部分看不到，必须提示
enum ReadThroughLimits {
    static let maxHeight: CGFloat = 60_000

    static func cappedHeight(_ contentHeight: CGFloat) -> (height: CGFloat, truncated: Bool) {
        contentHeight > maxHeight ? (maxHeight, true) : (contentHeight, false)
    }
}

/// 通读（spec §3.3）：当前文件夹全部文件竖排、完整展开；每项吸顶标题条。
/// 只渲染视口附近的项（LazyVStack），离开视口的 WebView 随视图释放（内存预算）
struct ReadThroughView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel

    private var columnWidth: CGFloat { CardGridView.baseWidth * browse.zoom * 4.2 }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVStack(spacing: 22, pinnedViews: [.sectionHeaders]) {
                    ForEach(Array(browse.items.enumerated()), id: \.element.id) { index, item in
                        Section {
                            ReadItemBody(item: item, width: min(columnWidth, geo.size.width - 40), viewportHeight: geo.size.height)
                                .background(Color.white)
                                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
                        } header: {
                            header(item, index: index)
                                .frame(width: min(columnWidth, geo.size.width - 40))
                        }
                    }
                }
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if browse.items.isEmpty { EmptyFilterResult(browse: browse) }
        }
    }

    private func header(_ item: BrowseItem, index: Int) -> some View {
        HStack(spacing: 8) {
            Badge(text: FileKind.badge(for: item.url))
            Text(item.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if !item.relativeDirectory.isEmpty {
                Text("· \(item.relativeDirectory)/").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("在翻阅中打开 ›") { browse.enterFlick(at: index) }
                .chromeButtonStyle()
                .font(.system(size: 11.5))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

private struct ReadItemBody: View {
    @EnvironmentObject var model: AppModel
    let item: BrowseItem
    let width: CGFloat
    let viewportHeight: CGFloat
    @State private var height: CGFloat = 240
    @State private var truncated = false

    var body: some View {
        switch item.kind {
        case .image:
            ThumbnailImage(item: item, width: width, contentMode: .fit)
                .frame(width: width, height: min(viewportHeight * 0.7, width * 0.75))
                .background(Color(white: 0.96))
        case .video:
            VideoPlayerView(file: item.url, autoPlay: false)
                .frame(width: width, height: min(viewportHeight * 0.65, width * 0.5625))
        case .pdf:
            PDFPagesView(url: item.url, width: width)
        case .document:
            DocumentView(file: item.url, paper: .light)
                .frame(width: width, height: min(viewportHeight * 0.85, 880))
        case .markdown, .html, .code, .json:
            VStack(spacing: 0) {
                AutoHeightWebView(item: item, theme: model.theme.resolvedRenderTheme, height: $height, truncated: $truncated)
                    .frame(width: width, height: height)
                if truncated {
                    Text("内容过长，在翻阅中查看全部")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.orange.opacity(0.1))
                }
            }
        case .other:
            FallbackView(file: item.url)
                .frame(width: width, height: 200)
        }
    }
}

/// PDF 通读：每页渲染为图片竖排（不用 PDFView，避免内层滚动吞掉外层滚轮）
private struct PDFPagesView: View {
    let url: URL
    let width: CGFloat
    @State private var pages: [CGImage] = []

    var body: some View {
        VStack(spacing: 10) {
            if pages.isEmpty {
                ProgressView().frame(height: 200)
            }
            ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                Image(decorative: page, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width - 36)
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            }
        }
        .padding(18)
        .frame(width: width)
        .background(Color(white: 0.92))
        .task(id: url) {
            let target = url
            let pixelWidth = width * 2
            pages = await Task.detached(priority: .utility) { () -> [CGImage] in
                guard let doc = PDFDocument(url: target) else { return [] }
                return (0..<min(doc.pageCount, 200)).compactMap { index in
                    guard let page = doc.page(at: index) else { return nil }
                    let bounds = page.bounds(for: .mediaBox)
                    let size = CGSize(width: pixelWidth, height: pixelWidth * bounds.height / max(bounds.width, 1))
                    var rect = CGRect(origin: .zero, size: size)
                    return page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: &rect, context: nil, hints: nil)
                }
            }.value
        }
    }
}

/// 高度随内容自适应的 WKWebView（与翻阅同一模板；滚轮转交外层 ScrollView）
private struct AutoHeightWebView: NSViewRepresentable {
    let item: BrowseItem
    let theme: String
    @Binding var height: CGFloat
    @Binding var truncated: Bool

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, truncated: $truncated) }

    func makeNSView(context: Context) -> PassThroughWebView {
        let configuration = WebViewService.makeConfiguration(allowsPageScript: item.kind != .html)
        configuration.userContentController.add(context.coordinator, name: WebViewService.messageHandlerName)
        let webView = PassThroughWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.start(item: item, theme: theme, in: webView)
        return webView
    }

    func updateNSView(_ nsView: PassThroughWebView, context: Context) {}

    static func dismantleNSView(_ nsView: PassThroughWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: WebViewService.messageHandlerName)
        nsView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        var truncated: Binding<Bool>
        private var item: BrowseItem?
        private var theme = "dark"

        init(height: Binding<CGFloat>, truncated: Binding<Bool>) {
            self.height = height
            self.truncated = truncated
        }

        @MainActor
        func start(item: BrowseItem, theme: String, in webView: WKWebView) {
            self.item = item
            self.theme = theme
            let resources = Bundle.main.resourceURL
            switch item.kind {
            case .markdown:
                if let resources { webView.loadFileURL(resources.appendingPathComponent("MarkdownTemplate.html"), allowingReadAccessTo: resources) }
            case .code, .json:
                if let template = WebViewService.codeTemplateURL, let resources { webView.loadFileURL(template, allowingReadAccessTo: resources) }
            default:
                WebViewService.loadStaticHTML(item.url, in: webView)
            }
        }

        @MainActor
        private func measure(_ webView: WKWebView) {
            webView.evaluateJavaScript("Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)") { [weak self] value, _ in
                guard let self, let h = value as? CGFloat, h > 0 else { return }
                let capped = ReadThroughLimits.cappedHeight(h + 8)
                self.height.wrappedValue = capped.height
                self.truncated.wrappedValue = capped.truncated
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                guard let item else { return }
                switch item.kind {
                case .markdown:
                    let url = item.url
                    let theme = theme
                    Task { @MainActor in
                        let text = await Task.detached(priority: .userInitiated) { WebViewService.markdownPayload(for: url).text }.value
                        let literal = (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
                        webView.evaluateJavaScript("window.flickview && window.flickview.render(\(literal), '\(theme)')", completionHandler: nil)
                    }
                case .code:
                    webView.evaluateJavaScript(WebViewService.codeRenderScript(WebViewService.codePayload(for: item.url), theme: theme), completionHandler: nil)
                case .json:
                    webView.evaluateJavaScript(WebViewService.codeRenderScript(OffscreenSnapshotter.prettyJSON(item.url), theme: theme), completionHandler: nil)
                default:
                    measure(webView)
                }
            }
        }

        nonisolated func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            MainActor.assumeIsolated {
                let decision = WebNavigationPolicy.decide(
                    target: navigationAction.request.url, current: webView.url,
                    isUserLink: navigationAction.navigationType == .linkActivated,
                    isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true
                )
                switch decision {
                case .allow: decisionHandler(.allow)
                case .cancel: decisionHandler(.cancel)
                case .openExternally(let url):
                    decisionHandler(.cancel)
                    NSWorkspace.shared.open(url)
                }
            }
        }

        nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], body["type"] as? String == "renderDone",
                      let webView = message.webView else { return }
                measure(webView)
                // Mermaid / KaTeX 可能在 renderDone 之后再撑高页面
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.measure(webView) }
            }
        }
    }
}

/// 内容高度已撑满时，把滚轮交给外层 ScrollView（否则 WKWebView 会吞掉滚动）
final class PassThroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}
