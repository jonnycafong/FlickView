import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 缩略图生成器（可替换：测试用假生成器，app 用 DefaultThumbnailGenerator）
@MainActor
protocol ThumbnailGenerating: AnyObject {
    func generate(url: URL, kind: FileKind, pixelWidth: Int, theme: String) async -> CGImage?
}

/// 一张缩略图的可观察状态（卡片视图订阅它）
@MainActor
final class ThumbnailEntry: ObservableObject {
    @Published fileprivate(set) var image: CGImage?
    @Published fileprivate(set) var failed = false
}

/// 缩略图服务：内存 LRU → 磁盘缓存 → 生成队列（并发上限、可见优先、不可见过久出队）
@MainActor
final class ThumbnailService {
    private let generator: ThumbnailGenerating
    private let cacheDirectory: URL
    /// 内存缓存预算（字节；按图像实际像素计）
    private let memoryBudgetBytes: Int
    private var memoryBytes = 0
    private var imageBytes: [ThumbnailKey: Int] = [:]
    private let concurrency: Int
    private var queue: ThumbnailQueue

    private var entries: [ThumbnailKey: ThumbnailEntry] = [:]
    /// 已有图像的键，最近使用在后（LRU）
    private var lru: [ThumbnailKey] = []
    private var running: Set<ThumbnailKey> = []
    /// 每个请求的原始 URL 与类型（键里只有路径）
    private var requests: [ThumbnailKey: (url: URL, kind: FileKind)] = [:]
    /// 被出队、尚未生成的请求，按路径记（重新可见时补回队列）
    private var dropped: [String: ThumbnailKey] = [:]

    init(
        generator: ThumbnailGenerating,
        cacheDirectory: URL = ThumbnailService.defaultCacheDirectory,
        memoryBudgetBytes: Int = 96 * 1024 * 1024,
        concurrency: Int = 3,
        staleAfter: TimeInterval = 2
    ) {
        self.generator = generator
        self.cacheDirectory = cacheDirectory
        self.memoryBudgetBytes = memoryBudgetBytes
        self.concurrency = concurrency
        self.queue = ThumbnailQueue(staleAfter: staleAfter)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    nonisolated static var defaultCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FlickView/Thumbnails", isDirectory: true)
    }

    /// 内存中持有图像的数量（测试与诊断用）
    var memoryCount: Int { lru.count }

    func entry(for url: URL, kind: FileKind, mtime: Date, pixelWidth: CGFloat, theme: String) -> ThumbnailEntry {
        let key = ThumbnailKey(
            path: url.path, mtime: mtime.timeIntervalSince1970,
            bucket: ThumbnailKey.bucket(forPixelWidth: pixelWidth), theme: theme
        )
        if let existing = entries[key] {
            touch(key)
            return existing
        }
        let entry = ThumbnailEntry()
        entries[key] = entry
        requests[key] = (url, kind)
        // 先按请求顺序占位入队（held），磁盘命中则撤销，未命中则放行生成
        queue.enqueue(key: key, url: url, kind: kind, visible: visiblePaths.contains(url.path), held: true)
        let file = cacheDirectory.appendingPathComponent(key.cacheFileName)
        Task { [weak self] in
            let cached = await Task.detached(priority: .userInitiated) { Self.readPNG(file) }.value
            guard let self else { return }
            if let cached {
                self.queue.remove(key)
                self.store(cached, for: key)
                self.pump()   // 命中的队首出队后，后面已放行的未命中请求要接着开始
            } else {
                self.queue.release(key)
                self.pump()
            }
        }
        return entry
    }

    /// 当前可见的文件路径（磁盘读取完成后才入队的请求据此决定优先级）
    private var visiblePaths: Set<String> = []

    func setVisible(_ url: URL, _ visible: Bool) {
        if visible { visiblePaths.insert(url.path) } else { visiblePaths.remove(url.path) }
        queue.setVisible(url, visible)
        if visible, let key = dropped.removeValue(forKey: url.path),
           entries[key]?.image == nil, !running.contains(key), let request = requests[key] {
            queue.enqueue(key: key, url: request.url, kind: request.kind, visible: true)
        }
        pump()
    }

    /// 该文件在该修改时间下是否已有缩略图（任一尺寸档、任一主题）
    func hasImage(for url: URL, mtime: Date) -> Bool {
        let stamp = mtime.timeIntervalSince1970
        return entries.contains { $0.key.path == url.path && $0.key.mtime == stamp && $0.value.image != nil }
    }

    /// 当前可见缩略图的就绪情况（首屏性能自测与诊断用）
    func readiness() -> (visible: Int, ready: Int, visibleImages: Int, readyImages: Int) {
        var visible = 0, ready = 0, visibleImages = 0, readyImages = 0
        for (key, entry) in entries where visiblePaths.contains(key.path) {
            let isImage = requests[key]?.kind == .image
            visible += 1
            if isImage { visibleImages += 1 }
            if entry.image != nil {
                ready += 1
                if isImage { readyImages += 1 }
            }
        }
        return (visible, ready, visibleImages, readyImages)
    }

    func cancelAll() {
        queue.removeAll()
        dropped.removeAll()
    }

    // MARK: - 私有

    private func pump() {
        while running.count < concurrency {
            let (job, staleKeys) = queue.next()
            for key in staleKeys { dropped[key.path] = key }
            guard let job else { return }
            running.insert(job.key)
            let side = job.key.bucket
            Task { [weak self] in
                guard let self else { return }
                let image = await self.generator.generate(url: job.url, kind: job.kind, pixelWidth: side, theme: job.key.theme)
                self.running.remove(job.key)
                if let image {
                    self.store(image, for: job.key)
                    let file = self.cacheDirectory.appendingPathComponent(job.key.cacheFileName)
                    Task.detached(priority: .utility) { Self.writePNG(image, to: file) }
                } else {
                    self.entries[job.key]?.failed = true
                }
                self.pump()
            }
        }
    }

    private func store(_ image: CGImage, for key: ThumbnailKey) {
        guard let entry = entries[key] else { return }
        entry.image = image
        let bytes = image.bytesPerRow * image.height
        memoryBytes += bytes - (imageBytes[key] ?? 0)
        imageBytes[key] = bytes
        touch(key)
        // 超出字节预算：从最久未用的开始淘汰（至少保留刚放入的这张）
        while memoryBytes > memoryBudgetBytes, lru.count > 1 {
            let evicted = lru.removeFirst()
            memoryBytes -= imageBytes.removeValue(forKey: evicted) ?? 0
            entries[evicted] = nil
            requests[evicted] = nil
        }
    }

    private func touch(_ key: ThumbnailKey) {
        guard entries[key]?.image != nil else { return }
        lru.removeAll { $0 == key }
        lru.append(key)
    }

    nonisolated static func readPNG(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    nonisolated static func writePNG(_ image: CGImage, to url: URL) {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return }
        try? (buffer as Data).write(to: url, options: .atomic)
    }
}
