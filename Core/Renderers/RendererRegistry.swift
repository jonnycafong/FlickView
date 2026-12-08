import SwiftUI

/// 协议注册表：FileKind → renderer 的唯一分发点（字典查表，无 if-else 分发链）
@MainActor
final class RendererRegistry {
    private let renderers: [FileKind: BaseCardRenderer]
    private let fallbackRenderer: BaseCardRenderer

    init(renderers: [BaseCardRenderer], fallback: BaseCardRenderer) {
        self.renderers = Dictionary(renderers.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        self.fallbackRenderer = fallback
    }

    static func standard(caches: RenderCaches) -> RendererRegistry {
        RendererRegistry(
            renderers: [
                MarkdownRenderer(caches: caches),
                HTMLRenderer(caches: caches),
                ImageRenderer(caches: caches),
                VideoRenderer(caches: caches),
                JSONRenderer(caches: caches),
                CodeRenderer(caches: caches),
                PDFRenderer(caches: caches),
                DocumentRenderer(caches: caches),
            ],
            fallback: FallbackRenderer(caches: caches)
        )
    }

    func renderer(for file: URL) -> BaseCardRenderer {
        renderers[FileKind.of(file)] ?? fallbackRenderer
    }

    /// 有专用 renderer 的文件（未注册类型走兜底，视为不支持）
    func isSupported(_ file: URL) -> Bool {
        renderers[FileKind.of(file)] != nil
    }

    /// 全部受支持扩展名（小写）
    var supportedExtensions: Set<String> {
        renderers.values.reduce(into: Set<String>()) { $0.formUnion($1.supportedExtensions) }
    }

    /// 扩展名 → 旧版徽标（iOS 收件箱筛选用；扫描在后台复用，避免逐文件访问 MainActor 注册表）
    var badgeMap: [String: String] {
        var map: [String: String] = [:]
        for renderer in renderers.values {
            for ext in renderer.supportedExtensions { map[ext] = renderer.badge }
        }
        return map
    }

    func makeView(for file: URL) -> AnyView {
        renderer(for: file).makeView(for: file)
    }

    func prepare(_ urls: [URL]) {
        urls.forEach { renderer(for: $0).prepare(for: $0) }
    }

    /// 新界面徽标（PY / WEBP / MD …）
    func badge(for file: URL) -> String {
        FileKind.badge(for: file)
    }

    /// 1F-A 向全部 renderer 注入点击翻页回调（含 fallback）
    func setPagingTapHandler(_ handler: @escaping (String) -> Void) {
        for renderer in renderers.values {
            renderer.onPagingTap = handler
        }
        fallbackRenderer.onPagingTap = handler
    }
}
