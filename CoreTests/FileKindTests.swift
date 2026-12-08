import XCTest
@testable import FlickViewCore

final class FileKindTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/run/\(name)") }

    func testClassifiesByExtension() {
        XCTAssertEqual(FileKind.of(url("report.md")), .markdown)
        XCTAssertEqual(FileKind.of(url("a.HTM")), .html)
        XCTAssertEqual(FileKind.of(url("deck.pdf")), .pdf)
        XCTAssertEqual(FileKind.of(url("score.py")), .code)
        XCTAssertEqual(FileKind.of(url("fix.patch")), .code)
        XCTAssertEqual(FileKind.of(url("data.json")), .json)
        XCTAssertEqual(FileKind.of(url("hero.webp")), .image)
        XCTAssertEqual(FileKind.of(url("a.svg")), .image)
        XCTAssertEqual(FileKind.of(url("archive.zip")), .other)
        XCTAssertEqual(FileKind.of(url("page.xhtml")), .html)
        XCTAssertEqual(FileKind.of(url("brief.docx")), .document)
        XCTAssertEqual(FileKind.of(url("brief.DOC")), .document)
        XCTAssertEqual(FileKind.of(url("note.rtf")), .document)
        XCTAssertEqual(FileKind.of(url("note.odt")), .document)
        XCTAssertEqual(FileKind.of(url("notes.rst")), .code)
        XCTAssertEqual(FileKind.of(url("book.adoc")), .code)
    }

    func testClassifiesByFileName() {
        XCTAssertEqual(FileKind.of(url("Dockerfile")), .code)
        XCTAssertEqual(FileKind.of(url("makefile")), .code)
        XCTAssertEqual(FileKind.of(url("README")), .code)
        XCTAssertEqual(FileKind.of(url("LICENSE")), .code)
    }

    func testLoadsRichTextDocument() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flickview-note-\(UUID().uuidString).rtf")
        let rtf = "{\\rtf1\\ansi hello flickview document}"
        try rtf.write(to: url, atomically: true, encoding: .ascii)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = DocumentLoader.plainText(at: url)
        XCTAssertEqual(text, "hello flickview document")
    }

    func testBadges() {
        XCTAssertEqual(FileKind.badge(for: url("score.py")), "PY")
        XCTAssertEqual(FileKind.badge(for: url("Dockerfile")), "DOCKER")
        XCTAssertEqual(FileKind.badge(for: url("hero.webp")), "WEBP")
        XCTAssertEqual(FileKind.badge(for: url("report.md")), "MD")
        XCTAssertEqual(FileKind.badge(for: url("archive.zip")), "FILE")
        XCTAssertEqual(FileKind.badge(for: url("brief.docx")), "DOCX")
    }

    func testFilterLabels() {
        XCTAssertEqual(FileKind.code.filterLabel, "代码与文本")
        XCTAssertEqual(FileKind.image.filterLabel, "图片")
    }

    func testHighlightLanguage() {
        XCTAssertEqual(FileKind.highlightLanguage(for: url("a.ts")), "typescript")
        XCTAssertEqual(FileKind.highlightLanguage(for: url("a.patch")), "diff")
        XCTAssertEqual(FileKind.highlightLanguage(for: url("a.py")), "python")
        XCTAssertNil(FileKind.highlightLanguage(for: url("run.log")))
    }

    @MainActor
    func testRegistryResolvesByKind() {
        let registry = RendererRegistry.standard(caches: RenderCaches())
        XCTAssertEqual(registry.renderer(for: url("a.md")).kind, .markdown)
        XCTAssertTrue(registry.isSupported(url("a.md")))
        XCTAssertFalse(registry.isSupported(url("x.zip")))
        XCTAssertEqual(registry.renderer(for: url("brief.docx")).kind, .document)
        XCTAssertTrue(registry.isSupported(url("page.html")))
        XCTAssertTrue(registry.isSupported(url("brief.docx")))
        XCTAssertEqual(registry.badge(for: url("a.py")), "PY")
    }
}
