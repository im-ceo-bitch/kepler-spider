import XCTest
@testable import Console

final class SpyderConversationPolicyTests: XCTestCase {
    func testFollowOnlyWhenReadingTheTail() {
        for mask in 0..<16 {
            XCTAssertEqual(SpyderConversationPolicy.followTail(
                readable: mask & 1 != 0, nearEnd: mask & 2 != 0,
                dragging: mask & 4 != 0, loadingEarlier: mask & 8 != 0), mask == 3)
        }
    }

    func testTimeBoundariesAndDayBreaks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let a = try XCTUnwrap(SpyderMessengerTimeline.date("2026-12-27T23:54:00.000Z"))
        let b = try XCTUnwrap(SpyderMessengerTimeline.date("2026-12-27T23:59:00Z"))
        let c = try XCTUnwrap(SpyderMessengerTimeline.date("2026-12-28T00:00:00Z"))
        XCTAssertTrue(SpyderConversationPolicy.grouped(a, b, sameSender: true, calendar: calendar))
        XCTAssertFalse(SpyderConversationPolicy.grouped(b, c, sameSender: true, calendar: calendar))
        XCTAssertFalse(SpyderConversationPolicy.grouped(a, b, sameSender: false, calendar: calendar))
        XCTAssertFalse(SpyderConversationPolicy.grouped(b, a, sameSender: true, calendar: calendar))
        XCTAssertFalse(SpyderConversationPolicy.grouped(nil, b, sameSender: true, calendar: calendar))
        XCTAssertNil(SpyderMessengerTimeline.date("invalid"))
    }

    func testReadingPositionAndSearchPrecedence() {
        let valid: Set<String> = ["older", "result"]
        XCTAssertEqual(SpyderConversationPolicy.anchor(requested: "result", saved: "older", contains: valid.contains), "result")
        XCTAssertEqual(SpyderConversationPolicy.anchor(requested: "gone", saved: "older", contains: valid.contains), "older")
        XCTAssertNil(SpyderConversationPolicy.anchor(requested: nil, saved: "gone", contains: valid.contains))
    }

    func testLimitsAndStableRowIDs() {
        XCTAssertTrue(SpyderConversationPolicy.permitsDraft(String(repeating: "я", count: 2000)))
        XCTAssertFalse(SpyderConversationPolicy.permitsDraft(String(repeating: "x", count: 2001)))
        XCTAssertFalse(SpyderConversationPolicy.permitsDraft(String(repeating: "👩‍🚀", count: 1000)))
        XCTAssertTrue(SpyderConversationPolicy.canStoreDraft(String(repeating: " ", count: 16_384)))
        XCTAssertFalse(SpyderConversationPolicy.canStoreDraft(String(repeating: " ", count: 16_385)))
        struct Sample: Identifiable { let id: Int }
        let rows = SpyderIndexedRows((0..<2048).map { Sample(id: $0) })
        XCTAssertEqual(rows.count, 2048)
        XCTAssertEqual(rows[119].id, 119)
        XCTAssertEqual(rows.last?.index, 2047)
    }

    func testReceiptsAndPartialViewport() {
        XCTAssertEqual(SpyderMessageReceipt(deliveredAt: nil, readAt: nil, queued: true), .queued)
        XCTAssertEqual(SpyderMessageReceipt(deliveredAt: nil, readAt: nil), .sent)
        XCTAssertEqual(SpyderMessageReceipt(deliveredAt: "d", readAt: nil), .delivered)
        XCTAssertEqual(SpyderMessageReceipt(deliveredAt: "d", readAt: "r"), .read)
        let rect = CGRect(x: 0, y: 0, width: 320, height: 400)
        let visible = SpyderReadViewport.visibleIDs(frames: [
            "visible": CGRect(x: 20, y: 376, width: 80, height: 60),
            "clipped": CGRect(x: 20, y: 377, width: 80, height: 60),
            "covered": CGRect(x: 20, y: 400, width: 80, height: 60)
        ], viewport: rect)
        XCTAssertEqual(visible, ["visible"])
    }
}
