import XCTest
import PDFKit
@testable import FlickViewCore

/// 测试用：生成 n 页 PDF
func makePDF(pages: Int, in dir: TempDir, name: String = "deck.pdf") throws -> URL {
    let url = dir.url.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 300, height: 400)
    guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
        throw NSError(domain: "test", code: 1)
    }
    for i in 0..<pages {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: CGFloat(i % 2), alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

@MainActor
final class PDFAndImageTests: XCTestCase {
    func testPdfDocumentCacheLoadsAndEvicts() throws {
        let dir = try TempDir()
        let pdf = try makePDF(pages: 3, in: dir)
        let cache = PDFDocumentCache()
        XCTAssertEqual(cache.document(for: pdf)?.pageCount, 3)
        XCTAssertEqual(cache.count, 1)
        cache.evict(keeping: [])
        XCTAssertEqual(cache.count, 0)
    }

    func testRegistryHasPdfRenderer() {
        let registry = RendererRegistry.standard(caches: RenderCaches())
        XCTAssertEqual(registry.renderer(for: URL(fileURLWithPath: "/t/a.pdf")).kind, .pdf)
        XCTAssertTrue(registry.isSupported(URL(fileURLWithPath: "/t/a.webp")))
    }

    #if os(macOS)
    func testSvgDecodesOnMac() throws {
        let dir = try TempDir()
        let svg = try dir.write(
            "a.svg",
            contents: #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="red"/></svg>"#
        )
        let result = ImageCacheService.decode(at: svg)
        XCTAssertNotNil(result.image)
        XCTAssertEqual(result.size, CGSize(width: 40, height: 20))
    }
    #endif
}
