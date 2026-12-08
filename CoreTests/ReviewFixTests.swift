import XCTest
import WebKit
@testable import FlickViewCore

/// 终审发现项的回归测试（每项先失败、修复后通过）
@MainActor
final class ReviewFixTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/review/\(name)") }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    // #1 缓存命中的队首不能卡住后面未命中的请求
    func testCacheHitAheadOfMissDoesNotStall() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 1_000_000
        let first = ThumbnailService(generator: fake, cacheDirectory: dir.url)
        let a = first.entry(for: url("a.md"), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
        await waitUntil { a.image != nil && (try? FileManager.default.contentsOfDirectory(atPath: dir.url.path).count) == 1 }
        for _ in 0..<5 {
            let service = ThumbnailService(generator: fake, cacheDirectory: dir.url)
            let cached = service.entry(for: url("a.md"), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
            let fresh = service.entry(for: url("b\(UUID().uuidString).md"), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
            await waitUntil { cached.image != nil && fresh.image != nil }
            XCTAssertNotNil(cached.image)
            XCTAssertNotNil(fresh.image, "未命中的请求被命中的队首卡住")
        }
    }

    // #5 符号链接：指向的目录与文件照常列出
    func testSymlinkedFolderAndFileAreListed() throws {
        let dir = try TempDir()
        let target = try TempDir()
        try target.write("inner.md")
        try FileManager.default.createSymbolicLink(at: dir.url.appendingPathComponent("linked"), withDestinationURL: target.url)
        let real = try dir.write("report.md")
        try FileManager.default.createSymbolicLink(at: dir.url.appendingPathComponent("latest.md"), withDestinationURL: real)
        XCTAssertEqual(FolderListing.subfolders(of: dir.url).map(\.lastPathComponent), ["linked"])
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: BrowseFilter()).map(\.name), ["latest.md", "report.md"])
    }

    // #7 左栏子文件夹列表缓存：只在进入/返回/显式刷新时重算
    func testSiblingsAreCachedUntilReload() throws {
        let dir = try TempDir()
        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("a"), withIntermediateDirectories: true)
        let browser = FolderBrowser(root: dir.url)
        XCTAssertEqual(browser.siblings.count, 1)
        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("b"), withIntermediateDirectories: true)
        XCTAssertEqual(browser.siblings.count, 1, "每次读取都重新列举目录")
        browser.reloadSiblings()
        XCTAssertEqual(browser.siblings.count, 2)
    }

    // #8 内存缓存按字节限额
    func testMemoryBudgetIsInBytes() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 1_000_000
        // 假图 8×8×4 = 256 字节，预算 600 字节 → 最多留 2 张
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url, memoryBudgetBytes: 600)
        for name in ["a.md", "b.md", "c.md"] {
            let e = service.entry(for: url(name), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
            await waitUntil { e.image != nil }
        }
        XCTAssertEqual(service.memoryCount, 2)
    }

    // #8 图片缩略图不再二次放大（尺寸档已含屏幕倍率）
    func testImageThumbnailNotUpscaledTwice() throws {
        let dir = try TempDir()
        let png = dir.url.appendingPathComponent("big.png")
        let ctx = CGContext(data: nil, width: 2000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ThumbnailService.writePNG(ctx.makeImage()!, to: png)
        let image = DefaultThumbnailGenerator.imageThumbnail(png, pixelWidth: 360)
        XCTAssertNotNil(image)
        XCTAssertLessThanOrEqual(max(image!.width, image!.height), 360)
    }

    func testHTMLPreviewDisablesPageScriptsAndUsesEphemeralStorage() {
        let configuration = WebViewService.makeConfiguration(allowsPageScript: false)
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.userContentController.userScripts.isEmpty)
        XCTAssertNil(configuration.urlSchemeHandler(forURLScheme: LocalFileSchemeHandler.scheme))
        XCTAssertTrue(WebViewService.makeConfiguration().defaultWebpagePreferences.allowsContentJavaScript)
    }

    // #10 Markdown 离屏/通读内容走 2MB 上限
    func testMarkdownPayloadIsCapped() throws {
        let dir = try TempDir()
        let md = try dir.write("huge.md", contents: String(repeating: "a", count: 2_100_000))
        let payload = WebViewService.markdownPayload(for: md)
        XCTAssertTrue(payload.truncated)
        XCTAssertEqual(payload.text.utf8.count, TextLoader.maxBytes)
    }

    // #3 支撑：按修改时间查询某文件是否已有缩略图
    func testHasImageIsPerMtime() async throws {
        let dir = try TempDir()
        let fake = FakeGenerator()
        fake.delayNanos = 1_000_000
        let service = ThumbnailService(generator: fake, cacheDirectory: dir.url)
        let e = service.entry(for: url("m.md"), kind: .markdown, mtime: Date(timeIntervalSince1970: 1), pixelWidth: 240, theme: "dark")
        await waitUntil { e.image != nil }
        XCTAssertTrue(service.hasImage(for: url("m.md"), mtime: Date(timeIntervalSince1970: 1)))
        XCTAssertFalse(service.hasImage(for: url("m.md"), mtime: Date(timeIntervalSince1970: 2)))
    }

    // #11 事件持续到达时，最长等待 maxWait 后也要触发一次
    func testCoalescerFiresWithinMaxWaitUnderContinuousEvents() {
        var coalescer = EventCoalescer(delay: 0.4, maxWait: 1.5)
        var fired: [TimeInterval] = []
        var t: TimeInterval = 0
        while t <= 3.0 {
            coalescer.noteEvent(at: t)
            if let due = coalescer.dueTime(), due <= t + 0.3 { fired.append(due); coalescer.didFire(at: due) }
            t += 0.3
        }
        XCTAssertFalse(fired.isEmpty, "事件每 0.3 秒到达一次时防抖永不触发")
        XCTAssertLessThanOrEqual(fired.first!, 1.5 + 0.01)
    }

    func testCoalescerTrailingFireAfterQuiet() {
        var coalescer = EventCoalescer(delay: 0.4, maxWait: 1.5)
        coalescer.noteEvent(at: 10)
        XCTAssertEqual(coalescer.dueTime()!, 10.4, accuracy: 0.001)
    }
}
