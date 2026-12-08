import Foundation
import WebKit

/// 自定义 scheme：flickview-local://<percent-encoded-absolute-path>
/// 供页面内 fetch 读取本地文件（WKWebView 阻止 file 源 XHR/fetch，此为合规替代——
/// handler 运行在 app 进程内，读取走 app 自身已获得的文件访问权限）。
/// 安全边界：只允许读取发起页面所在目录之内的文件（WebNavigationPolicy.isLocalReadAllowed），
/// 防止 AI 生成的 HTML 读取其他订阅目录或 app 自身数据
final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "flickview-local"

    private static let mimeByExtension: [String: String] = [
        "html": "text/html", "htm": "text/html",
        "css": "text/css",
        "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json",
        "txt": "text/plain", "md": "text/plain",
        "xml": "application/xml", "svg": "image/svg+xml",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp",
        "pdf": "application/pdf", "csv": "text/csv",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let raw = url.absoluteString
        let prefix = "\(Self.scheme)://"
        guard raw.hasPrefix(prefix) else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let encodedPath = String(raw.dropFirst(prefix.count))
        let path = encodedPath.removingPercentEncoding ?? encodedPath
        let fileURL = URL(fileURLWithPath: path)
        let pageURL = MainActor.assumeIsolated { webView.url }
        guard WebNavigationPolicy.isLocalReadAllowed(path: path, pageURL: pageURL) else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = Self.mimeByExtension[fileURL.pathExtension.lowercased()] ?? "application/octet-stream"
        let isText = mime.hasPrefix("text") || mime.contains("json") || mime.contains("javascript") || mime.contains("xml")
        // 带 CORS 头的 HTTP 响应：file:// 源页面 XHR 此 scheme 属跨域请求，无 CORS 头会被拦截
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": isText ? "\(mime); charset=utf-8" : mime,
                "Content-Length": "\(data.count)",
                "Access-Control-Allow-Origin": "*",
                "Access-Control-Allow-Methods": "GET, OPTIONS",
                "Access-Control-Allow-Headers": "*",
                "Cache-Control": "no-store",
            ]
        ) ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: isText ? "utf-8" : nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
