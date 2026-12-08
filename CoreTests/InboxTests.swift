import XCTest
@testable import FlickViewCore

final class FileNamingTests: XCTestCase {
    func testAppendsOriginalExtension() {
        XCTAssertEqual(FileNaming.fileName(fromInput: "report", originalExtension: "md"), "report.md")
    }

    func testDoesNotDoubleExtension() {
        // 回归：Mac 保留对话框默认填「a.md」曾产出 a.md.md
        XCTAssertEqual(FileNaming.fileName(fromInput: "a.md", originalExtension: "md"), "a.md")
        XCTAssertEqual(FileNaming.fileName(fromInput: "A.MD ", originalExtension: "md"), "A.md")
    }

    func testRejectsEmptyAndHidden() {
        XCTAssertNil(FileNaming.fileName(fromInput: "   ", originalExtension: "md"))
        XCTAssertNil(FileNaming.fileName(fromInput: ".md", originalExtension: "md"))
        XCTAssertNil(FileNaming.fileName(fromInput: ".secret", originalExtension: "md"))
    }

    func testSanitizesPathSeparators() {
        XCTAssertNil(FileNaming.fileName(fromInput: "../x/y", originalExtension: "md"))   // 不能写出目标目录
        XCTAssertEqual(FileNaming.fileName(fromInput: "a/b", originalExtension: "md"), "a-b.md")
    }

    func testNoExtensionFile() {
        XCTAssertEqual(FileNaming.fileName(fromInput: "noext", originalExtension: ""), "noext")
    }

    func testUniqueNameNumbersWithoutOverwrite() throws {
        let dir = try TempDir()
        XCTAssertEqual(FileNaming.uniqueName(for: "a.md", in: dir.url), "a.md")
        try dir.write("a.md")
        XCTAssertEqual(FileNaming.uniqueName(for: "a.md", in: dir.url), "a 2.md")
        try dir.write("a 2.md")
        XCTAssertEqual(FileNaming.uniqueName(for: "a.md", in: dir.url), "a 3.md")
        try dir.write("noext")
        XCTAssertEqual(FileNaming.uniqueName(for: "noext", in: dir.url), "noext 2")   // 无尾点
    }
}

final class BatchClustererTests: XCTestCase {
    private func entry(_ dir: String, _ name: String, minutesAgo: Double) -> InboxEntry {
        InboxEntry(
            url: URL(fileURLWithPath: "/tmp/\(dir)/\(name)"),
            name: name, size: 1,
            mtime: Date(timeIntervalSince1970: 1_000_000 - minutesAgo * 60),
            badge: "MD"
        )
    }

    func testSplitsOnTenMinuteGapAndDirectory() {
        let entries = [
            entry("a", "1.md", minutesAgo: 0),
            entry("a", "2.md", minutesAgo: 5),
            entry("a", "3.md", minutesAgo: 30),   // 与上一个隔 25 分钟 → 新批
            entry("b", "4.md", minutesAgo: 1),    // 不同目录 → 新批
        ]
        let batches = BatchClusterer.cluster(entries)
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(batches.first?.fileURLs.map(\.lastPathComponent), ["1.md", "2.md"])   // 最新批在前
    }

    func testOrganizeLabelsEveryEntry() {
        let (entries, batches) = InboxScanner.organize([
            entry("a", "old.md", minutesAgo: 60),
            entry("a", "new.md", minutesAgo: 0),
        ])
        XCTAssertEqual(entries.map(\.name), ["new.md", "old.md"])
        XCTAssertEqual(batches.count, 2)
        XCTAssertTrue(entries.allSatisfy { $0.batchLabel.hasPrefix("批 ") })
    }

    func testVisibleBatchesDropsEmpty() {
        let (_, batches) = InboxScanner.organize([
            entry("a", "x.md", minutesAgo: 0),
            entry("a", "y.md", minutesAgo: 60),
        ])
        let visible = InboxScanner.visibleBatches(batches, visible: [URL(fileURLWithPath: "/tmp/a/y.md")])
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible[0].fileURLs.map(\.lastPathComponent), ["y.md"])
    }
}

final class InboxSearchTests: XCTestCase {
    func testNormalize() {
        XCTAssertNil(InboxSearch.normalize("  \n"))
        XCTAssertEqual(InboxSearch.normalize(" JSON "), "json")
    }

    func testContentMatchFindsTextNotInName() throws {
        // 回归：iOS 全文扫描曾因变量遮蔽永远命中 0 条
        let dir = try TempDir()
        let hit = try dir.write("notes.md", contents: "包含 Needle 的正文")
        let miss = try dir.write("other.md", contents: "无关内容")
        let entries = InboxScanner.scan(directory: dir.url, badgeMap: ["md": "MD"])
        let query = InboxSearch.normalize("needle")!
        let names = InboxSearch.nameMatches(entries, query: query)
        XCTAssertTrue(names.isEmpty)
        let candidates = InboxSearch.contentCandidates(entries, excluding: names)
        let content = InboxSearch.contentMatches(candidates, query: query)
        XCTAssertEqual(content.map(\.lastPathComponent), [hit.lastPathComponent])
        XCTAssertFalse(content.contains { $0.lastPathComponent == miss.lastPathComponent })
    }

    func testImagesAndLargeFilesSkipped() {
        let image = InboxEntry(url: URL(fileURLWithPath: "/tmp/a.png"), name: "a.png", size: 10, mtime: Date(), badge: "IMG")
        let huge = InboxEntry(url: URL(fileURLWithPath: "/tmp/b.md"), name: "b.md", size: 3_000_000, mtime: Date(), badge: "MD")
        XCTAssertTrue(InboxSearch.contentCandidates([image, huge], excluding: []).isEmpty)
    }

    func testScanSkipsHiddenAndDirectories() throws {
        let dir = try TempDir()
        try dir.write("a.md")
        try dir.write(".hidden.md")
        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let names = InboxScanner.scan(directory: dir.url, badgeMap: [:]).map(\.name)
        XCTAssertEqual(names, ["a.md"])
    }
}

/// 测试用临时目录（析构自动清理）
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("flickview-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult
    func write(_ name: String, contents: String = "x") throws -> URL {
        let file = url.appendingPathComponent(name)
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
