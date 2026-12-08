import XCTest
@testable import FlickViewCore

@MainActor
final class ViewerModelTests: XCTestCase {
    private let caches = RenderCaches()
    private lazy var registry = RendererRegistry.standard(caches: caches)
    // 用兜底类型（.txt）避免预加载创建 WKWebView
    private let files = (1...3).map { URL(fileURLWithPath: "/tmp/f\($0).txt") }

    private func makeViewer(anchor: Int = 0) -> ViewerModel {
        let viewer = ViewerModel()
        viewer.open(files: files, anchor: files[anchor], registry: registry, caches: caches)
        return viewer
    }

    func testOpenEmptyIsNotCompleted() {
        // 回归：open([]) 曾被当作「已全部处理」
        let viewer = ViewerModel()
        viewer.open(files: [], anchor: files[0], registry: registry, caches: caches)
        XCTAssertFalse(viewer.queueCompleted)
        XCTAssertFalse(viewer.isPresenting)
    }

    func testRemovingLastFileKeepsPresentingCompletion() {
        // 回归：iOS 完成态因 currentFile=nil 直接退出导航而不可达
        let viewer = makeViewer()
        files.forEach { viewer.removeAndAdvance($0) }
        XCTAssertTrue(viewer.queueCompleted)
        XCTAssertNil(viewer.currentFile)
        XCTAssertTrue(viewer.isPresenting)
        viewer.close()
        XCTAssertFalse(viewer.isPresenting)
    }

    func testRemoveAdvancesToNext() {
        let viewer = makeViewer(anchor: 1)
        viewer.removeAndAdvance(files[1])
        XCTAssertEqual(viewer.currentFile, files[2])
    }

    func testPruneDoesNotReaddAndKeepsCurrent() {
        // 回归：iOS「保留」后重扫把文件补回队列
        let viewer = makeViewer(anchor: 1)
        viewer.removeAndAdvance(files[0])            // 已保留：移出队列（文件仍在磁盘）
        viewer.prune(keeping: Set(files))           // 重扫：全部文件都还在
        XCTAssertEqual(viewer.files, [files[1], files[2]])
        XCTAssertEqual(viewer.currentFile, files[1])
    }

    func testPruneRemovesVanishedCurrent() {
        let viewer = makeViewer(anchor: 1)
        viewer.prune(keeping: [files[0], files[2]])
        XCTAssertEqual(viewer.currentFile, files[2])
        viewer.prune(keeping: [])
        XCTAssertTrue(viewer.queueCompleted)
    }

    func testRegistryKnowsHtm() {
        XCTAssertTrue(registry.isSupported(URL(fileURLWithPath: "/tmp/a.htm")))
        XCTAssertEqual(registry.badgeMap["htm"], "HTML")
        XCTAssertEqual(registry.badgeMap["jpeg"], "IMG")
    }
}

final class WebNavigationPolicyTests: XCTestCase {
    private let page = URL(fileURLWithPath: "/Users/me/out/report.html")

    func testExternalLinkOpensInBrowser() {
        let link = URL(string: "https://example.com")!
        XCTAssertEqual(
            WebNavigationPolicy.decide(target: link, current: page, isUserLink: true, isMainFrame: true),
            .openExternally(link)
        )
    }

    func testScriptRedirectToRemoteBlocked() {
        XCTAssertEqual(
            WebNavigationPolicy.decide(target: URL(string: "https://evil.test")!, current: page, isUserLink: false, isMainFrame: true),
            .cancel
        )
    }

    func testRemoteIframeBlocked() {
        XCTAssertEqual(
            WebNavigationPolicy.decide(target: URL(string: "https://cdn.test/x")!, current: page, isUserLink: false, isMainFrame: false),
            .cancel
        )
    }

    func testClickToOtherLocalFileBlockedButAnchorAllowed() {
        let other = URL(fileURLWithPath: "/Users/me/out/other.html")
        XCTAssertEqual(WebNavigationPolicy.decide(target: other, current: page, isUserLink: true, isMainFrame: true), .cancel)
        let anchor = URL(string: page.absoluteString + "#section")!
        XCTAssertEqual(WebNavigationPolicy.decide(target: anchor, current: page, isUserLink: true, isMainFrame: true), .allow)
    }

    func testInitialFileLoadAllowed() {
        XCTAssertEqual(WebNavigationPolicy.decide(target: page, current: nil, isUserLink: false, isMainFrame: true), .allow)
    }

    func testLocalReadScopedToPageDirectory() {
        XCTAssertTrue(WebNavigationPolicy.isLocalReadAllowed(path: "/Users/me/out/data.json", pageURL: page))
        XCTAssertTrue(WebNavigationPolicy.isLocalReadAllowed(path: "/Users/me/out/sub/a.css", pageURL: page))
        XCTAssertFalse(WebNavigationPolicy.isLocalReadAllowed(path: "/Users/me/out/../secret.json", pageURL: page))
        XCTAssertFalse(WebNavigationPolicy.isLocalReadAllowed(path: "/Users/me/outside/x.json", pageURL: page))
        XCTAssertFalse(WebNavigationPolicy.isLocalReadAllowed(path: "/Users/me/output/x.json", pageURL: page))  // 前缀同名目录
        XCTAssertFalse(WebNavigationPolicy.isLocalReadAllowed(path: "/etc/passwd", pageURL: nil))
    }
}
