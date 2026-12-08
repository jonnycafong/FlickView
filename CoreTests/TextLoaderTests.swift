import XCTest
@testable import FlickViewCore

final class TextLoaderTests: XCTestCase {
    func testTruncatesAt2MB() throws {
        let dir = try TempDir()
        let file = try dir.write("big.log", contents: String(repeating: "a", count: 2_100_000))
        let result = TextLoader.load(file)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.text.utf8.count, 2_000_000)
    }

    func testTruncationKeepsValidUTF8() throws {
        let dir = try TempDir()
        let file = try dir.write("cn.txt", contents: "中文")   // 6 字节
        let result = TextLoader.load(file, maxBytes: 4)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.text, "中")
    }

    func testSmallFileNotTruncated() throws {
        let dir = try TempDir()
        let file = try dir.write("a.py", contents: "print(1)\n")
        let result = TextLoader.load(file)
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(result.text, "print(1)\n")
    }

    func testInvalidUTF8IsTolerated() throws {
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("bin.txt")
        try Data([0x61, 0xFF, 0x62]).write(to: file)
        let result = TextLoader.load(file)
        XCTAssertTrue(result.text.hasPrefix("a"))
        XCTAssertTrue(result.text.hasSuffix("b"))
    }
}
