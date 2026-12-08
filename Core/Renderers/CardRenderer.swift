import SwiftUI
#if os(macOS)
import AppKit
#endif

/// PRD 规定的渲染协议：按扩展名注册，注册表分发，禁止 if-else 分发链
@MainActor
protocol CardRenderer {
    var supportedExtensions: Set<String> { get }
    func makeView(for file: URL) -> AnyView
}

/// 注册表内部持有的基类：统一 prepare（预加载钩子）与 badge（页脚徽标）
@MainActor
class BaseCardRenderer: CardRenderer {
    let kind: FileKind
    var supportedExtensions: Set<String> { kind.extensions }
    /// 旧版格式徽标（MD/HTML/IMG/JSON/EXT；iOS 筛选仍依赖）。新界面用 FileKind.badge(for:)
    let badge: String
    let caches: RenderCaches
    /// 1F-A 点击翻页回调（左/右半屏），由注册表统一注入
    var onPagingTap: ((String) -> Void)?

    init(kind: FileKind, badge: String, caches: RenderCaches) {
        self.kind = kind
        self.badge = badge
        self.caches = caches
    }

    func makeView(for file: URL) -> AnyView {
        AnyView(EmptyStateView(note: "该格式未实现渲染"))
    }

    /// 预加载钩子：ViewerModel 在翻页后对当前 ±1 文件调用
    func prepare(for file: URL) {}
}

/// 各 renderer 共享的渲染缓存与 WebView 池
@MainActor
final class RenderCaches {
    let web = WebViewService()
    let images = ImageCacheService()
    let texts = TextCacheService()
    let pdfs = PDFDocumentCache()
    var jsonStates: [URL: JSONTreeState] = [:]

    func jsonState(for file: URL) -> JSONTreeState {
        if let s = jsonStates[file] { return s }
        let s = JSONTreeState()
        jsonStates[file] = s
        return s
    }

    func evictAll(keeping: Set<URL>) {
        web.evict(keeping: keeping)
        images.evict(keeping: keeping)
        texts.evict(keeping: keeping)
        pdfs.evict(keeping: keeping)
    }
}

@MainActor
final class TextCacheService {
    private var cache: [URL: String] = [:]

    func content(for url: URL) -> String {
        if let s = cache[url] { return s }
        let s = (try? String(contentsOf: url, encoding: .utf8)) ?? "〈无法以 UTF-8 读取此文件〉"
        cache[url] = s
        return s
    }

    func evict(keeping: Set<URL>) {
        cache = cache.filter { keeping.contains($0.key) }
    }
}

final class ImageEntry: ObservableObject {
    @Published var cgImage: CGImage?
    @Published var pixelSize: CGSize = .zero
    /// 缩放/平移状态（NSView 直接读写；跨 Tab 切换保留）
    var scale: CGFloat?
    var offset: CGSize = .zero
    var userAdjusted = false
    weak var attachedView: ZoomPanImageView?
}

@MainActor
final class ImageCacheService {
    private var entries: [URL: ImageEntry] = [:]
    private var inFlight: Set<URL> = []

    func entry(for url: URL) -> ImageEntry? { entries[url] }

    /// 当前缓存的图片条目数（诊断用）
    var count: Int { entries.count }

    func entryOrCreate(for url: URL) -> ImageEntry {
        if let e = entries[url] { return e }
        let e = ImageEntry()
        entries[url] = e
        return e
    }

    /// ImageIO 降采样解码（8000×6000 大图只解到 4096px，保证缩放流畅）
    func prepare(for url: URL) {
        _ = entryOrCreate(for: url)
        guard entries[url]?.cgImage == nil, !inFlight.contains(url) else { return }
        inFlight.insert(url)
        let workURL = url
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.decode(at: workURL)
            guard let self else { return }
            await MainActor.run {
                self.inFlight.remove(workURL)
                if let entry = self.entries[workURL] {
                    entry.pixelSize = result.size
                    entry.cgImage = result.image
                }
            }
        }
    }

    nonisolated static func decode(at url: URL) -> (image: CGImage?, size: CGSize) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0 else {
            return decodeVector(at: url)
        }
        var size = CGSize.zero
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any] {
            let w = props[kCGImagePropertyPixelWidth] as? CGFloat ?? 0
            let h = props[kCGImagePropertyPixelHeight] as? CGFloat ?? 0
            let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
            size = orientation > 4 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ] as CFDictionary
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
        return (image, size)
    }

    func evict(keeping: Set<URL>) {
        entries = entries.filter { keeping.contains($0.key) }
    }

    /// ImageIO 无法解码的矢量图（SVG）：macOS 用 NSImage 光栅化（长边 ≤4096px）；iOS 无系统 SVG 解码，返回空
    nonisolated static func decodeVector(at url: URL) -> (image: CGImage?, size: CGSize) {
        #if os(macOS)
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else {
            return (nil, .zero)
        }
        let size = image.size
        let scale = min(2, 4096 / max(size.width, size.height))   // 小图 2× 保证清晰，大图限长边 4096
        var rect = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
        return (image.cgImage(forProposedRect: &rect, context: nil, hints: nil), size)
        #else
        return (nil, .zero)
        #endif
    }
}
