import XCTest
import CoreGraphics
@testable import FlickViewCore

/// 可控的假生成器：记录调用顺序、统计最大并发
@MainActor
final class FakeGenerator: ThumbnailGenerating {
    var delayNanos: UInt64 = 50_000_000
    private(set) var calls: [String] = []
    private(set) var running = 0
    private(set) var maxRunning = 0

    func generate(url: URL, kind: FileKind, pixelWidth: Int, theme: String) async -> CGImage? {
        calls.append(url.lastPathComponent)
        running += 1
        maxRunning = max(maxRunning, running)
        try? await Task.sleep(nanoseconds: delayNanos)
        running -= 1
        return Self.solidImage()
    }

    static func solidImage() -> CGImage? {
        let ctx = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        ctx?.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx?.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx?.makeImage()
    }
}

@MainActor
final class ThumbnailTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/thumbs/\(name)") }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func request(_ service: ThumbnailService, _ name: String, mtime: TimeInterval = 1) -> ThumbnailEntry {
        service.entry(for: url(name), kind: .markdown, mtime: Date(timeIntervalSince1970: mtime), pixelWidth: 240, theme: "dark")
    }

    func testBucketSelection() {
        XCTAssertEqual(ThumbnailKey.bucket(forPixelWidth: 100), 160)
        XCTAssertEqual(ThumbnailKey.bucket(forPixelWidth: 241), 360)
        XCTAssertEqual(ThumbnailKey.bucket(forPixelWidth: 2000), 810)
    }

    func testKeyChangesWithMtime() {
        let a = ThumbnailKey(path: "/a.md", mtime: 1, bucket: 240, theme: "dark")
        let b = ThumbnailKey(path: "/a.md", mtime: 2, bucket: 240, theme: "dark")
        XCTAssertNotEqual(a.cacheFileName, b.cacheFileName)
        XCTAssertTrue(a.cacheFileName.hasSuffix(".png"))
    }

    func testConcurrencyNeverExceedsLimit() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url, concurrency: 3)
        let entries = (0..<10).map { request(service, "f\($0).md") }
        await waitUntil { entries.allSatisfy { $0.image != nil } }
        XCTAssertTrue(entries.allSatisfy { $0.image != nil })
        XCTAssertEqual(fake.maxRunning, 3)
        XCTAssertEqual(fake.calls.count, 10)
    }

    func testVisibleBeatsEarlierInvisible() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url, concurrency: 1)
        let a = request(service, "a.md")
        _ = request(service, "b.md")
        let c = request(service, "c.md")
        service.setVisible(url("c.md"), true)
        await waitUntil { a.image != nil && c.image != nil && fake.calls.count == 3 }
        // 可见的 c 先于更早请求但不可见的 a、b
        XCTAssertEqual(fake.calls.first, "c.md")
        XCTAssertLessThan(fake.calls.firstIndex(of: "c.md")!, fake.calls.firstIndex(of: "b.md")!)
    }

    func testDiskCacheHitSkipsGenerator() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        let first = ThumbnailService(generator: fake, cacheDirectory: dir.url)
        let e1 = request(first, "a.md")
        await waitUntil { e1.image != nil }
        await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: dir.url.path).count) == 1 }

        let second = ThumbnailService(generator: fake, cacheDirectory: dir.url)
        let e2 = request(second, "a.md")
        await waitUntil { e2.image != nil }
        XCTAssertNotNil(e2.image)
        XCTAssertEqual(fake.calls.count, 1)
    }

    func testMemoryLRUEvicts() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 1_000_000
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url, memoryBudgetBytes: 600)   // 假图 256 字节 → 留 2 张
        for name in ["a.md", "b.md", "c.md"] {
            let e = request(service, name)
            await waitUntil { e.image != nil }
        }
        await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: dir.url.path).count) == 3 }
        XCTAssertEqual(service.memoryCount, 2)
        let again = request(service, "a.md")   // 已被淘汰出内存 → 从磁盘恢复，不重新生成
        await waitUntil { again.image != nil }
        XCTAssertNotNil(again.image)
        XCTAssertEqual(fake.calls.count, 3)
    }

    func testStaleInvisibleRequestsAreDropped() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 300_000_000
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url, concurrency: 1, staleAfter: 0.1)
        let a = request(service, "a.md")
        _ = request(service, "b.md")   // 不可见且在 a 生成期间超过 staleAfter → 出队
        await waitUntil { a.image != nil }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(fake.calls, ["a.md"])
        service.setVisible(url("b.md"), true)   // 重新可见 → 重新入队
        await waitUntil { fake.calls.count == 2 }
        XCTAssertEqual(fake.calls, ["a.md", "b.md"])
    }

    func testReadinessCountsVisibleEntries() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 1_000_000
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url)
        let a = service.entry(for: url("a.png"), kind: .image, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
        _ = service.entry(for: url("b.md"), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
        service.setVisible(url("a.png"), true)
        service.setVisible(url("b.md"), true)
        await waitUntil { a.image != nil && service.readiness().ready == 2 }
        let readiness = service.readiness()
        XCTAssertEqual(readiness.visible, 2)
        XCTAssertEqual(readiness.ready, 2)
        XCTAssertEqual(readiness.visibleImages, 1)
        XCTAssertEqual(readiness.readyImages, 1)
        service.setVisible(url("b.md"), false)
        XCTAssertEqual(service.readiness().visible, 1)
    }

    func testPdfThumbnailUsesFirstPageOnly() async throws {
        let dir = try TempDir()
        let pdf = try makePDF(pages: 50, in: dir)
        let start = Date()
        let image = await DefaultThumbnailGenerator().generate(url: pdf, kind: .pdf, pixelWidth: 360, theme: "dark")
        XCTAssertNotNil(image)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
