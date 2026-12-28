import Foundation
import XCTest
@testable import Console

final class SpyderIdentityReliabilityTests: XCTestCase {
    func testRevocationIsNotFinalizedByARegisteredName() throws {
        let key = String(repeating: "b", count: 64)
        let revocation = SpiderGenesisPolicy.Pending(stage: "device_active", until: 42, target: key)
        let saved = try JSONEncoder().encode(revocation)
        let restored = try JSONDecoder().decode(SpiderGenesisPolicy.Pending.self, from: saved)
        XCTAssertTrue(restored.waiting(stage: "device_active", height: 42, activeName: "name.spyder"))
        XCTAssertFalse(restored.waiting(stage: "device_active", height: 42, activeName: nil,
                                        confirmedRevocation: { $0 == key }))
    }

    func testRecoveryCannotSubmitPreviousWordsAfterAnError() {
        var recovery = RecoveryInputModel()
        let synthetic = Array(repeating: "sample", count: 24).joined(separator: " ")
        XCTAssertTrue(recovery.paste(synthetic))
        let accepted = recovery.paste("invalid replacement")
        XCTAssertFalse(accepted)
        XCTAssertEqual(recovery.completePhrase, synthetic)
        XCTAssertNil(recovery.candidate(hasInputIssue: !accepted, requiredCount: 24))
    }

    func testPassHistoryRequiresReviewAndAStillSafePreview() {
        let preview = ["first harmless request", "second harmless request"]
        XCTAssertEqual(PassCloudPrivacy.approvedContext(preview, reviewed: true, capture: false, secrets: []), preview)
        XCTAssertTrue(PassCloudPrivacy.approvedContext([], reviewed: true, capture: false, secrets: []).isEmpty)
        XCTAssertTrue(PassCloudPrivacy.approvedContext(preview, reviewed: false, capture: false, secrets: []).isEmpty)
        XCTAssertTrue(PassCloudPrivacy.approvedContext(preview, reviewed: true, capture: true, secrets: []).isEmpty)
        XCTAssertTrue(PassCloudPrivacy.approvedContext(preview, reviewed: true, capture: false, secrets: ["harmless"]).isEmpty)
        XCTAssertTrue(PassCloudPrivacy.approvedContext(Array(repeating: "request", count: 5),
                                                       reviewed: true, capture: false, secrets: []).isEmpty)
    }
}
