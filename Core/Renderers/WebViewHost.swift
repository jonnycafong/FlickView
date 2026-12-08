import SwiftUI
import WebKit

/// WKWebView 挂载点：make 时从池里取（命中即复用，保证 Tab 往返状态不丢）
#if os(macOS)
struct WebViewHost: NSViewRepresentable {
    let loader: () -> WKWebView

    func makeNSView(context: Context) -> WKWebView {
        loader()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
struct WebViewHost: UIViewRepresentable {
    let loader: () -> WKWebView

    func makeUIView(context: Context) -> WKWebView {
        loader()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
