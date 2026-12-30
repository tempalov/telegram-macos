import Foundation
import PlatformServices
import XCTest

final class DesktopSharingTests: XCTestCase {
    private final class FakeTransport: DesktopShareTransport {
        struct Record {
            let request: DesktopShareRequest
            let window: AnyObject
            let completion: (Bool) -> Void
        }

        var records: [Record] = []

        func showShareUI(
            _ request: DesktopShareRequest,
            for window: AnyObject,
            completion: @escaping (Bool) -> Void
        ) {
            records.append(Record(request: request, window: window, completion: completion))
        }

        func finish(_ index: Int, shared: Bool) {
            records[index].completion(shared)
        }
    }

    private final class FakeWindow {}

    private let transport = FakeTransport()
    private lazy var sharing = DesktopSharing(transport: transport)
    private var results: [Bool] = []

    func testSharePickerIsAvailableOnlyWithATransport() {
        XCTAssertFalse(Platform.headless().sharing.isAvailable)
        XCTAssertTrue(Platform.headless(sharing: sharing).sharing.isAvailable)
    }

    func testTextSanitizationStripsNULAndDropsEmptyStrings() {
        let items: [PlatformShareItem] = [
            .text("hello\0world"),
            .text("\0"),
            .text(""),
            .text("plain"),
        ]
        XCTAssertEqual(DesktopSharing.sanitize(items), [.text("helloworld"), .text("plain")])
    }

    private func expect(_ allowed: Bool, _ links: [String], _ item: (URL) -> PlatformShareItem) {
        for link in links { XCTAssertEqual(URL(string: link).map { !DesktopSharing.sanitize([item($0)]).isEmpty } ?? false, allowed, link) }
    }

    func testURISanitizationAllowsOnlyWellFormedSchemes() {
        expect(true, ["https://telegram.org/share", "http://example.com", "mailto:user@example.com", "tel:+123456"]) { .url($0) }
        expect(false, ["https://", "https:///path", "ftp://example.com/file", "javascript:alert(1)", "https://example.com/%00"]) { .url($0) }
        expect(false, ["mailto:", "mailto:?subject=Test", "tel:?context=Office"]) { .url($0) }
    }

    func testFileSanitizationRequiresCleanLocalAbsoluteFileURLs() {
        expect(true, ["file:///tmp/photo.png", "file:///home/user/a%20b.png"]) { .file($0) }
        expect(false, ["file://server/share/photo.png", "https://example.com/photo.png", "file:///tmp/photo%00.png"]) { .file($0) }
        expect(false, ["file:///tmp/photo.png?x=1", "file:///tmp/photo.png#frag", "file://user@localhost/tmp/photo.png"]) { .file($0) }
    }

    func testItemCapAndCustomCap() {
        let items = (0 ..< 100).map { PlatformShareItem.text("item \($0)") }
        XCTAssertEqual(DesktopSharing.sanitize(items).count, DesktopSharing.defaultMaxItems)
        XCTAssertEqual(DesktopSharing.sanitize(items, maxItems: 3).count, 3)
        XCTAssertEqual(DesktopSharing.sanitize(items, maxItems: 0), [])
        XCTAssertEqual(DesktopSharing.sanitize(items).first, .text("item 0"))
        XCTAssertEqual(DesktopSharing.sanitize(items).last, .text("item 63"))
    }

    func testAnchorRectIsNormalizedToNonNegativeFiniteValues() {
        let rect = DesktopShareRect(CGRect(x: .nan, y: -.infinity, width: -10, height: .infinity))
        XCTAssertEqual(rect, DesktopShareRect(x: 0, y: 0, width: 0, height: 0))

        let normal = DesktopShareRect(CGRect(x: 1.5, y: 2.5, width: 30, height: 40))
        XCTAssertEqual(normal, DesktopShareRect(x: 1.5, y: 2.5, width: 30, height: 40))
    }

    func testAnchorEdgeMapping() {
        XCTAssertEqual(DesktopShareAnchorEdge(.minX), .left)
        XCTAssertEqual(DesktopShareAnchorEdge(.minY), .top)
        XCTAssertEqual(DesktopShareAnchorEdge(.maxX), .right)
        XCTAssertEqual(DesktopShareAnchorEdge(.maxY), .bottom)
    }

    func testShowPickerDropsAllInvalidItemsWithoutContactingTransport() {
        sharing.showPicker(
            items: [.text(""), .file(URL(string: "https://example.com/x")!)],
            relativeTo: CGRect(x: 0, y: 0, width: 10, height: 10),
            in: FakeWindow(),
            preferredEdge: .minY,
            completion: { self.results.append($0) }
        )
        XCTAssertEqual(results, [false])
        XCTAssertTrue(transport.records.isEmpty)
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }

    func testConcurrentRequestsAreIsolatedByToken() {
        var first: [Bool] = []
        var second: [Bool] = []
        let windows = [FakeWindow(), FakeWindow()]
        sharing.showPicker(items: [.text("one")], relativeTo: CGRect(x: 0, y: 0, width: 1, height: 1), in: windows[0], preferredEdge: .minX) { first.append($0) }
        sharing.showPicker(items: [.text("two")], relativeTo: CGRect(x: 0, y: 0, width: 1, height: 1), in: windows[1], preferredEdge: .maxX) { second.append($0) }

        XCTAssertEqual(transport.records.count, 2)
        XCTAssertNotEqual(transport.records[0].request.token, transport.records[1].request.token)
        XCTAssertTrue(transport.records[0].window === windows[0] && transport.records[1].window === windows[1])
        XCTAssertEqual(transport.records[0].request.preferredEdge, .left)
        XCTAssertEqual(transport.records[1].request.preferredEdge, .right)
        XCTAssertEqual(sharing.pendingRequestCount, 2)

        transport.finish(1, shared: true)
        XCTAssertEqual(second, [true])
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(sharing.pendingRequestCount, 1)

        transport.finish(0, shared: false)
        XCTAssertEqual(first, [false])
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }

    func testCompletionFiresExactlyOnceEvenIfTransportCompletesTwice() {
        sharing.showPicker(items: [.text("x")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY) { self.results.append($0) }
        transport.finish(0, shared: true)
        transport.finish(0, shared: false)
        XCTAssertEqual(results, [true])
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }

    func testCancelCompletesWithFalseAndExactlyOnce() {
        sharing.showPicker(items: [.text("x")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY) { self.results.append($0) }
        let token = transport.records[0].request.token
        sharing.cancel(token: token)
        transport.finish(0, shared: true)
        XCTAssertEqual(results, [false])
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }

    func testCancelAllCompletesEveryPendingRequestWithFalse() {
        sharing.showPicker(items: [.text("a")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY) { self.results.append($0) }
        sharing.showPicker(items: [.text("b")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY) { self.results.append($0) }
        sharing.cancelAll()
        XCTAssertEqual(results, [false, false])
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }

    func testReleasingProviderCompletesOutstandingPickerOnce() {
        var sharing: DesktopSharing? = DesktopSharing(transport: transport)
        sharing?.showPicker(items: [.text("message")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY) { self.results.append($0) }
        sharing = nil
        XCTAssertEqual(results, [false])
        transport.finish(0, shared: true)
        XCTAssertEqual(results, [false])
    }

    func testNilCompletionDoesNotTrackPendingState() {
        sharing.showPicker(items: [.text("x")], relativeTo: .zero, in: FakeWindow(), preferredEdge: .minY, completion: nil)
        XCTAssertEqual(sharing.pendingRequestCount, 0)
    }
}
