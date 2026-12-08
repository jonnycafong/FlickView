import AVFoundation
import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import WebKit
import QuickLookThumbnailing
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 默认缩略图生成：图片 ImageIO 降采样；PDF 首页；md/html/代码/json 用与翻阅相同的模板离屏截图；其他走系统 QuickLook
@MainActor
final class DefaultThumbnailGenerator: ThumbnailGenerating {
    /// 离屏渲染视口（pt）：宽 600（缩进卡片后正文仍可辨认），高按瀑布流文档上限 1.7 倍取
    static let viewport = CGSize(width: 600, height: 1020)
    static let renderTimeout: TimeInterval = 5

    func generate(url: URL, kind: FileKind, pixelWidth: Int, theme: String) async -> CGImage? {
        switch kind {
        case .image:
            // 尺寸档已含屏幕倍率，不再二次放大
            return await Task.detached(priority: .utility) { Self.imageThumbnail(url, pixelWidth: pixelWidth) }.value
        case .video:
            return await Task.detached(priority: .utility) { Self.videoThumbnail(url, pixelWidth: pixelWidth) }.value
        case .pdf:
            return await Task.detached(priority: .utility) { Self.pdfThumbnail(url, pixelWidth: pixelWidth) }.value
        case .markdown, .html, .code, .json:
            #if os(macOS)
            return await OffscreenSnapshotter.snapshot(url: url, kind: kind, pixelWidth: pixelWidth, theme: theme)
            #else
            return nil   // iOS 本轮不改界面，离屏网页截图留待 iOS 改造
            #endif
        case .document, .other:
            return await Self.quickLookThumbnail(url, pixelWidth: pixelWidth)
        }
    }

    nonisolated static func imageThumbnail(_ url: URL, pixelWidth maxPixel: Int) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(url as CFURL, options), CGImageSourceGetCount(source) > 0 {
            let thumbOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions)
        }
        return ImageCacheService.decodeVector(at: url).image
    }

    /// 视频缩略图：截取前段画面帧并自动应用旋转元数据（竖屏视频不歪斜）
    nonisolated static func videoThumbnail(_ url: URL, pixelWidth: Int) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelWidth) * 1.5)
        let times: [CMTime] = [CMTime(seconds: 0.5, preferredTimescale: 600), .zero]
        for time in times {
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                return image
            }
        }
        return nil
    }

    /// 只取第 1 页（500 页 PDF 也不会全量解析）
    nonisolated static func pdfThumbnail(_ url: URL, pixelWidth: Int) -> CGImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0 else { return nil }
        let size = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelWidth) * bounds.height / bounds.width)
        let image = page.thumbnail(of: size, for: .mediaBox)
        #if os(macOS)
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #else
        return image.cgImage
        #endif
    }

    static func quickLookThumbnail(_ url: URL, pixelWidth: Int) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: pixelWidth, height: pixelWidth * 4 / 3),
            scale: 1, representationTypes: .thumbnail
        )
        let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return representation?.cgImage
    }
}

#if os(macOS)
/// 离屏 WKWebView 截图：挂在屏幕外的无边框窗口里（WebKit 需要窗口才会绘制），
/// 渲染完成（renderDone）或超时后截图；导航与本地读取沿用翻阅时的安全边界
@MainActor
final class OffscreenSnapshotter: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let webView: WKWebView
    private let window: NSWindow
    private var finished = false
    private var onLoaded: (() -> Void)?
    private var onRendered: (() -> Void)?
    fileprivate var markdownText: String?
    fileprivate var codePayload: WebViewService.CodePayload?

    private init(theme: String, kind: FileKind) {
        let configuration = WebViewService.makeConfiguration(allowsPageScript: kind != .html)
        let frame = CGRect(origin: .zero, size: DefaultThumbnailGenerator.viewport)
        webView = WKWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        configuration.userContentController.add(self, name: WebViewService.messageHandlerName)
        webView.navigationDelegate = self
        webView.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
    }

    static func snapshot(url: URL, kind: FileKind, pixelWidth: Int, theme: String) async -> CGImage? {
        // 文本内容先在后台读好（2MB 上限），主线程只做 WebView 操作
        let markdown = kind == .markdown ? await Task.detached(priority: .utility) { WebViewService.markdownPayload(for: url).text }.value : nil
        let code = (kind == .code || kind == .json) ? await Task.detached(priority: .utility) {
            kind == .json ? Self.prettyJSON(url) : WebViewService.codePayload(for: url)
        }.value : nil
        let snapper = OffscreenSnapshotter(theme: theme, kind: kind)
        snapper.markdownText = markdown
        snapper.codePayload = code
        defer { snapper.tearDown() }
        guard await snapper.load(url: url, kind: kind, theme: theme) else { return nil }
        return await snapper.capture(pixelWidth: pixelWidth)
    }

    private func load(url: URL, kind: FileKind, theme: String) async -> Bool {
        let resources = Bundle.main.resourceURL
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finish = { if !resumed { resumed = true; continuation.resume() } }
            onRendered = finish
            onLoaded = { [weak self] in
                guard let self else { return finish() }
                switch kind {
                case .markdown:
                    let text = self.markdownText ?? ""
                    let literal = (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
                    self.webView.evaluateJavaScript("window.flickview && window.flickview.render(\(literal), '\(theme)')", completionHandler: nil)
                case .code, .json:
                    if let payload = self.codePayload {
                        self.webView.evaluateJavaScript(WebViewService.codeRenderScript(payload, theme: theme), completionHandler: nil)
                    } else {
                        finish()
                    }
                default:
                    // html：页面自身完成即可，留 300ms 给脚本与样式
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finish() }
                }
            }
            switch kind {
            case .markdown:
                if let resources { webView.loadFileURL(resources.appendingPathComponent("MarkdownTemplate.html"), allowingReadAccessTo: resources) }
            case .code, .json:
                if let template = WebViewService.codeTemplateURL, let resources { webView.loadFileURL(template, allowingReadAccessTo: resources) }
            default:
                WebViewService.loadStaticHTML(url, in: webView)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + DefaultThumbnailGenerator.renderTimeout) { finish() }
        }
        return !finished
    }

    private func capture(pixelWidth: Int) async -> CGImage? {
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(pixelWidth) / Double(window.backingScaleFactor))
        let image: NSImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, _ in continuation.resume(returning: image) }
        }
        guard let image else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private func tearDown() {
        finished = true
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebViewService.messageHandlerName)
        webView.stopLoading()
        window.orderOut(nil)
        window.contentView = nil
    }

    /// JSON 缩略图：格式化文本（非法 JSON 原样显示）
    nonisolated static func prettyJSON(_ url: URL) -> WebViewService.CodePayload {
        let loaded = TextLoader.load(url)
        if let data = loaded.text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: pretty, encoding: .utf8) {
            return .init(text: text, language: "json", truncated: loaded.truncated)
        }
        return .init(text: loaded.text, language: nil, truncated: loaded.truncated)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { onLoaded?() }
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
            decisionHandler(decision == .allow ? .allow : .cancel)
        }
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            if type == "renderDone" || type == "renderError" { onRendered?() }
        }
    }
}
#endif
