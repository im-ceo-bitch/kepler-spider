import Foundation
import XCTest
import SpyderPayKit
@testable import Console

final class SpyderPayRecurringRunDisplayTests: XCTestCase {
    private func fixture(state: String, attempt: Int) throws -> SandboxRecurringRun {
        let json = """
        {"id":"00000000-0000-4000-8000-000000000001","state":"\(state)","reason":null,"due":1800000000,"attempt":\(attempt),"amount":85000,"created":1800000000}
        """
        return try JSONDecoder().decode(SandboxRecurringRun.self, from: Data(json.utf8))
    }
    func testVisibleSummaryUsesServerValues() throws {
        let run = try fixture(state: "paid", attempt: 2)
        let text = SpyderPayRecurringRunDisplay.summary(run, hidden: false)
        XCTAssertTrue(text.contains(run.amount.formatted() + " UZS"))
        XCTAssertTrue(text.contains(" · paid · попытка 2"))
        XCTAssertTrue(text.contains(Date(timeIntervalSince1970: TimeInterval(run.due)).formatted(date: .abbreviated, time: .shortened)))
    }
    func testHiddenSummaryDoesNotExposeAmount() throws {
        let run = try fixture(state: "declined", attempt: 3)
        let text = SpyderPayRecurringRunDisplay.summary(run, hidden: true)
        XCTAssertFalse(text.contains(run.amount.formatted()))
        XCTAssertTrue(text.contains("•••• UZS · declined · попытка 3"))
    }
}
