import SwiftUI
import PDFKit

/// PDF 渲染：系统 PDFKit（不增包体），连续滚动、适配宽度，翻阅缩放按适配比例倍乘
final class PDFRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .pdf, badge: "PDF", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(PDFHostView(file: file, cache: caches.pdfs))
    }

    override func prepare(for file: URL) {
        _ = caches.pdfs.document(for: file)
    }

    /// 翻阅缩放：1 = 适配宽度
    func setZoom(_ factor: CGFloat, for file: URL) {
        guard let view = caches.pdfs.view(for: file) else { return }
        view.scaleFactor = view.scaleFactorForSizeToFit * factor
    }
}

/// 已打开的 PDFDocument 与当前挂载的 PDFView（弱引用）
@MainActor
final class PDFDocumentCache {
    private var documents: [URL: PDFDocument] = [:]
    private let views = NSMapTable<NSURL, PDFView>.strongToWeakObjects()

    var count: Int { documents.count }

    func document(for url: URL) -> PDFDocument? {
        if let doc = documents[url] { return doc }
        guard let doc = PDFDocument(url: url) else { return nil }
        documents[url] = doc
        return doc
    }

    func register(_ view: PDFView, for url: URL) {
        views.setObject(view, forKey: url as NSURL)
    }

    func view(for url: URL) -> PDFView? {
        views.object(forKey: url as NSURL)
    }

    func evict(keeping: Set<URL>) {
        documents = documents.filter { keeping.contains($0.key) }
    }
}

#if os(macOS)
struct PDFHostView: NSViewRepresentable {
    let file: URL
    let cache: PDFDocumentCache

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}

    private func configure(_ view: PDFView) {
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.document = cache.document(for: file)
        cache.register(view, for: file)
    }
}
#else
struct PDFHostView: UIViewRepresentable {
    let file: URL
    let cache: PDFDocumentCache

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.document = cache.document(for: file)
        cache.register(view, for: file)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
#endif
