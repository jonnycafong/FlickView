import XCTest
@testable import FlickViewCore

final class FolderListingTests: XCTestCase {
    private func mkdir(_ dir: TempDir, _ path: String) throws -> URL {
        let url = dir.url.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func setMtime(_ url: URL, secondsAgo: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-secondsAgo)], ofItemAtPath: url.path
        )
    }

    func testSubfoldersSkipHiddenAndPackagesNaturalOrder() throws {
        let dir = try TempDir()
        for name in ["run-10", "run-2", ".git", "App.app"] { _ = try mkdir(dir, name) }
        try dir.write("file.md")
        XCTAssertEqual(FolderListing.subfolders(of: dir.url).map(\.lastPathComponent), ["run-2", "run-10"])
    }

    func testItemsFilterAndSort() throws {
        let dir = try TempDir()
        let b = try dir.write("b.md", contents: String(repeating: "x", count: 1000))
        let a = try dir.write("a.py", contents: String(repeating: "y", count: 3000))
        let c = try dir.write("c.png", contents: "z")
        try setMtime(b, secondsAgo: 3600)
        try setMtime(a, secondsAgo: 10)
        try setMtime(c, secondsAgo: 7200)

        var filter = BrowseFilter()
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: filter).map(\.name), ["a.py", "b.md", "c.png"])
        filter.sort = .modified
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: filter).first?.name, "a.py")
        filter.sort = .size
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: filter).first?.name, "a.py")
        filter.kinds = [.markdown]
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: filter).map(\.name), ["b.md"])
    }

    func testIncludeSubfoldersGroupsByRelativeDirectory() throws {
        let dir = try TempDir()
        try dir.write("z.md")
        _ = try mkdir(dir, "sources/deep")
        try dir.write("sources/a.md")
        try dir.write("sources/deep/b.md")
        var filter = BrowseFilter()
        XCTAssertEqual(FolderListing.items(in: dir.url, filter: filter).map(\.name), ["z.md"])
        filter.includeSubfolders = true
        let items = FolderListing.items(in: dir.url, filter: filter)
        XCTAssertEqual(items.map(\.relativeDirectory), ["", "sources", "sources/deep"])
        XCTAssertEqual(items.first?.name, "z.md")
    }

    func testFileCountStopsAtLimit() throws {
        let dir = try TempDir()
        _ = try mkdir(dir, "sub")
        for i in 0..<20 { try dir.write("f\(i).txt") }
        for i in 0..<10 { try dir.write("sub/g\(i).txt") }
        XCTAssertEqual(FolderListing.fileCount(in: dir.url, limit: 10), 10)
        XCTAssertEqual(FolderListing.fileCount(in: dir.url), 30)
    }

    func testUnreadableSubfolderIsListedButEmpty() throws {
        let dir = try TempDir()
        let locked = try mkdir(dir, "locked")
        try dir.write("locked/secret.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(FolderListing.subfolders(of: dir.url).map(\.lastPathComponent), ["locked"])
        XCTAssertEqual(FolderListing.items(in: locked, filter: BrowseFilter()), [])
        XCTAssertFalse(FolderListing.isReadable(locked))
        XCTAssertTrue(FolderListing.isReadable(dir.url))
    }

    func testSearchCoversCodeFiles() throws {
        let dir = try TempDir()
        try dir.write("a.py", contents: "x = 'needle'")
        try dir.write("b.png", contents: "needle")
        let items = FolderListing.items(in: dir.url, filter: BrowseFilter())
        let candidates = InboxSearch.contentCandidates(items, excluding: [])
        XCTAssertEqual(candidates.map(\.name), ["a.py"])
        XCTAssertEqual(InboxSearch.contentMatches(candidates, query: "needle").map(\.lastPathComponent), ["a.py"])
        XCTAssertEqual(InboxSearch.nameMatches(items, query: "b.p").map(\.lastPathComponent), ["b.png"])
    }
}

@MainActor
final class FolderBrowserTests: XCTestCase {
    private var dir: TempDir!
    private var root: URL { dir.url.resolvingSymlinksInPath() }

    override func setUp() async throws {
        dir = try TempDir()
        for path in ["r1/s1", "r1/s2", "r2"] {
            try FileManager.default.createDirectory(
                at: dir.url.appendingPathComponent(path), withIntermediateDirectories: true
            )
        }
    }

    private func sub(_ path: String) -> URL { root.appendingPathComponent(path) }

    func testEnterAndGoUp() {
        let browser = FolderBrowser(root: root)
        XCTAssertEqual(browser.siblings.map(\.lastPathComponent), ["r1", "r2"])
        // 默认无沙盒自由模式：只要不在 `/` 且父目录可读，均可继续向上返回
        XCTAssertTrue(browser.canGoUp)
        XCTAssertTrue(browser.enter(sub("r1")))
        XCTAssertEqual(browser.cwd.lastPathComponent, "r1")
        XCTAssertEqual(browser.selected.lastPathComponent, "s1")
        XCTAssertTrue(browser.canGoUp)
        browser.goUp()
        XCTAssertEqual(browser.cwd, root)
        XCTAssertEqual(browser.selected.lastPathComponent, "r1")
        XCTAssertFalse(browser.enter(sub("r2")))
        XCTAssertEqual(browser.selected.lastPathComponent, "r2")
        XCTAssertEqual(browser.cwd, root)

        // 继续向上突破初始打开目录，进入父目录并自动选中刚才的 root
        let expectedParent = FolderListing.normalized(root.deletingLastPathComponent())
        XCTAssertTrue(browser.goUp())
        XCTAssertEqual(browser.cwd, expectedParent)
        XCTAssertEqual(browser.selected, root)
    }

    func testLockToRootModeStopsAtRoot() {
        let browser = FolderBrowser(root: root, lockToRoot: true)
        XCTAssertFalse(browser.canGoUp)
        XCTAssertFalse(browser.goUp())
        XCTAssertEqual(browser.cwd, browser.root)
        XCTAssertEqual(browser.selected, browser.root)
        browser.reveal(URL(fileURLWithPath: "/"))
        XCTAssertEqual(browser.selected, browser.root)
    }

    func testRevealJumpsToAncestorAndAboveRoot() {
        let browser = FolderBrowser(root: root)
        browser.enter(sub("r1"))          // cwd = r1, selected = s1
        browser.reveal(sub("r1"))         // 点路径里的 r1：左栏回到 root 层并选中 r1
        XCTAssertEqual(browser.cwd, root)
        XCTAssertEqual(browser.selected.lastPathComponent, "r1")
        browser.reveal(root)              // 点根：选中根本身
        XCTAssertEqual(browser.selected, root)

        let parent = FolderListing.normalized(root.deletingLastPathComponent())
        browser.reveal(parent)            // 无沙盒下点根以上的父目录：直接跳到父目录
        XCTAssertEqual(browser.cwd, parent)
        XCTAssertEqual(browser.selected, parent)
    }

    func testMoveSelection() {
        let browser = FolderBrowser(root: root)
        browser.select(sub("r1"))
        XCTAssertTrue(browser.moveSelection(+1))
        XCTAssertEqual(browser.selected.lastPathComponent, "r2")
        XCTAssertFalse(browser.moveSelection(+1))
        XCTAssertEqual(browser.selected.lastPathComponent, "r2")
    }

    func testBackAndForwardHistory() {
        let browser = FolderBrowser(root: root)
        XCTAssertFalse(browser.canGoBack)
        XCTAssertFalse(browser.canGoForward)

        // 单击选中子目录也能返回上一步（回到 root）
        browser.select(sub("r1"))
        XCTAssertTrue(browser.canGoBack)
        browser.select(sub("r2"))
        XCTAssertEqual(browser.selected.lastPathComponent, "r2")

        XCTAssertTrue(browser.goBack())
        XCTAssertEqual(browser.selected.lastPathComponent, "r1")
        XCTAssertTrue(browser.canGoForward)

        XCTAssertTrue(browser.goBack())
        XCTAssertEqual(browser.selected, browser.root)
        XCTAssertFalse(browser.canGoBack)

        XCTAssertTrue(browser.goForward())
        XCTAssertEqual(browser.selected.lastPathComponent, "r1")

        // 双击进入子目录后返回上一步，恢复原目录层级与选中项
        XCTAssertTrue(browser.enter(sub("r1")))
        XCTAssertEqual(browser.cwd.lastPathComponent, "r1")
        XCTAssertEqual(browser.selected.lastPathComponent, "s1")

        XCTAssertTrue(browser.goBack())
        XCTAssertEqual(browser.cwd, browser.root)
        XCTAssertEqual(browser.selected.lastPathComponent, "r1")
    }
}
