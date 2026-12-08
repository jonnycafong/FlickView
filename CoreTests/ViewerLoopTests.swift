import XCTest
@testable import FlickViewCore

@MainActor
final class ViewerLoopTests: XCTestCase {
    private let caches = RenderCaches()
    private lazy var registry = RendererRegistry.standard(caches: caches)
    private let files = (1...3).map { URL(fileURLWithPath: "/tmp/loop\($0).txt") }

    private func viewer(at anchor: Int) -> ViewerModel {
        let viewer = ViewerModel()
        viewer.open(files: files, anchor: files[anchor], registry: registry, caches: caches)
        return viewer
    }

    func testLoopWrapsAround() {
        let v = viewer(at: 2)
        v.loops = true
        v.go(+1)
        XCTAssertEqual(v.index, 0)
        XCTAssertNil(v.edgeHint)
        v.go(-1)
        XCTAssertEqual(v.index, 2)
    }

    func testNoLoopShowsEdgeHint() {
        let v = viewer(at: 2)
        v.go(+1)
        XCTAssertEqual(v.index, 2)
        XCTAssertEqual(v.edgeHint, .last)
    }

    func testInvalidJSONIsDetected() {
        XCTAssertNil(JSONTreeView.parse("{\"a\": 1,"))
        XCTAssertNotNil(JSONTreeView.parse("{\"a\": 1}"))
    }
}
