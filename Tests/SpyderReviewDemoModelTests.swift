import XCTest
@testable import Console

final class SpyderReviewDemoModelTests: XCTestCase {
    func testTransfersAndReset() {
        var model = SpyderReviewDemoModel()
        XCTAssertFalse(model.transfer("0"))
        XCTAssertFalse(model.transfer("-5"))
        XCTAssertFalse(model.transfer("1250.01"))
        XCTAssertFalse(model.transfer("1e2"))
        XCTAssertTrue(model.transfer("10.25"))
        XCTAssertEqual(model.balance, Decimal(string: "1239.75")!)
        model.receiveSample()
        XCTAssertEqual(model.events.count, 2)
        XCTAssertEqual(SpyderReviewDemoModel().balance, 1250)
    }
    func testVaultCRUDAndSearch() {
        var model = SpyderReviewDemoModel()
        XCTAssertEqual(model.search("Find password for Google").count, 1)
        var entry = SpyderReviewDemoModel.Entry(title: "Example", username: "demo", password: "sample")
        XCTAssertTrue(model.save(entry))
        entry.title = "Edited"
        XCTAssertTrue(model.save(entry))
        XCTAssertEqual(model.search("Edited").first, entry)
        model.delete(entry.id)
        XCTAssertTrue(model.search("Edited").isEmpty)
    }
    func testIdentityAndChat() {
        var model = SpyderReviewDemoModel()
        XCTAssertFalse(model.rename("a b"))
        XCTAssertTrue(model.rename("review_123"))
        XCTAssertFalse(model.send("  "))
        XCTAssertTrue(model.send("hello"))
        XCTAssertEqual(model.messages.last?.text, "hello")
        XCTAssertEqual(SpyderReviewDemoModel().username, "review-demo")
    }
}
