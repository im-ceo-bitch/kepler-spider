import XCTest
import Foundation
import SpyderPayKit
#if canImport(Console)
@testable import Console
#endif

final class SpyderPayBankOperationTests: XCTestCase {
    private let source = "00000000-0000-0000-0000-000000000001"
    private let target = "00000000-0000-0000-0000-000000000002"
    private let op = "00000000-0000-0000-0000-000000000003"
    private let challengeID = "00000000-0000-0000-0000-000000000004"
    private func decode<T: Decodable>(_ data: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: data))
    }
    private func p2p(_ r: SpyderPayBankOperation, state: String = "pending", fee: Int = 500) throws -> SandboxP2P {
        var d: [String: Any] = ["id": op, "request_id": r.request, "source_card": source, "target_card": target, "state": state, "currency": "UZS", "ledger": "virtual_bank", "amount": 100000, "fee": fee, "total": 100000 + fee, "created": 100, "expires": 200, "sandbox": true, "real_money": false]
        if state != "pending" { d["finalized"] = 150 }; return try decode(d)
    }
    private func otp(_ r: SpyderPayBankOperation, amount: Int = 100500, state: String = "verified") throws -> SandboxBankCardChallenge {
        try decode(["challenge_id": challengeID, "request_id": r.authRequest, "card_id": source, "purpose": "authenticate", "state": state, "currency": "UZS", "method": "simulated_3ds_challenge", "operation_ref": op, "amount": amount, "expires_at": 200, "attempts_remaining": 5, "sandbox": true, "payment_authority": false])
    }
    private func funding(_ r: SpyderPayBankOperation, bankState: String? = nil) throws -> SandboxFunding {
        var d: [String: Any] = ["id": op, "request_id": r.request, "card_id": source, "account": target, "provider": "sandbox-bank", "direction": "deposit", "state": "confirmed", "currency": "UZS", "amount": 100000, "created": 100, "expires": 200, "sandbox": true, "real_money": false, "payment_authority": false]
        if let bankState { d["bank_state"] = bankState; d["bank_intent_id"] = challengeID }; return try decode(d)
    }
    func testDraftRoundTripPreservesRequestIDs() throws {
        let r = SpyderPayBankOperation(kind: .p2p, card: source, target: target, amount: 100000)
        let copy = try JSONDecoder().decode(SpyderPayBankOperation.self, from: JSONEncoder().encode(r))
        try copy.validate(); XCTAssertEqual(copy.requestID, r.requestID); XCTAssertEqual(copy.authRequestID, r.authRequestID); XCTAssertFalse(copy.canExecute)
    }
    func testVerifiedOTPIsNotSettlementAndSubmittedBlocksReplay() throws {
        var r = SpyderPayBankOperation(kind: .p2p, card: source, target: target, amount: 100000)
        r.p2p = try p2p(r); r.challenge = try otp(r); try r.validate()
        XCTAssertTrue(r.canExecute); XCTAssertFalse(r.settled)
        r.submitted = true; try r.validate(); XCTAssertFalse(r.canExecute); XCTAssertFalse(r.terminal)
        r.p2p = try p2p(r, state: "settled"); try r.validate(); XCTAssertTrue(r.settled); XCTAssertTrue(r.terminal)
    }
    func testRejectChangedFeeOrOTPAmount() throws {
        var r = SpyderPayBankOperation(kind: .p2p, card: source, target: target, amount: 100000)
        r.p2p = try p2p(r, fee: 0); XCTAssertThrowsError(try r.validate())
        r.p2p = try p2p(r); r.challenge = try otp(r, amount: 100000); XCTAssertThrowsError(try r.validate())
    }
    func testFundingConfirmedDoesNotMeanSettlement() throws {
        var r = SpyderPayBankOperation(kind: .deposit, card: source, target: target, amount: 100000)
        r.funding = try funding(r); r.challenge = try otp(r, amount: 100000); r.submitted = true; try r.validate()
        XCTAssertFalse(r.terminal); XCTAssertFalse(r.settled); XCTAssertFalse(r.canExecute); XCTAssertFalse(r.canCancel)
        r.funding = try funding(r, bankState: "unknown"); try r.validate(); XCTAssertFalse(r.terminal)
        r.funding = try funding(r, bankState: "settled"); try r.validate(); XCTAssertTrue(r.terminal); XCTAssertTrue(r.settled)
    }
    func testCancelledP2PNotPaid() throws {
        var r = SpyderPayBankOperation(kind: .p2p, card: source, target: target, amount: 100000)
        r.p2p = try p2p(r, state: "cancelled"); try r.validate(); XCTAssertTrue(r.terminal); XCTAssertFalse(r.settled); XCTAssertFalse(r.canExecute)
    }
    func testRejectSelfTransferAndUnknownFixture() throws {
        XCTAssertThrowsError(try SpyderPayBankOperation(kind: .p2p, card: source, target: source, amount: 1).validate())
        XCTAssertThrowsError(try SpyderPayBankOperation(kind: .link, fixture: "unknown").validate())
    }
}
