import Foundation
import XCTest
import SpyderPayKit
#if canImport(Console)
@testable import Console
#endif

final class SpyderPayServiceOperationTests: XCTestCase {
    private let card = "00000000-0000-0000-0000-000000000001"
    private let invoiceID = "00000000-0000-0000-0000-000000000002"
    private let operation = "00000000-0000-0000-0000-000000000003"
    private let service = "00000000-0000-0000-0000-000000000004"
    private let merchant = "merchant-test"
    private func decode<T: Decodable>(_ d: [String: Any]) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: d)) }
    private func invoice(real: Bool = false) throws -> SandboxInvoice {
        try decode(["id":invoiceID,"merchant":merchant,"state":"pending","currency":"UZS","ledger":"virtual_bank","payment_link":"spiderpay://sandbox/invoice/"+invoiceID,"amount":1000,"created":100,"expires":200,"refunded_total":0,"sandbox":true,"real_money":real,"service_account_id":service,"service_code":"gas"])
    }
    private func checkout(_ r: SpyderPayServiceOperation, state: String = "pending", recipient: String? = nil) throws -> SandboxCheckout {
        var d: [String: Any] = ["id":operation,"request_id":r.request,"invoice_id":invoiceID,"card_id":card,"merchant":recipient ?? merchant,"state":state,"currency":"UZS","ledger":"virtual_bank","amount":1000,"total":1000,"fee":0,"created":100,"expires":200,"sandbox":true,"real_money":false,"service_account_id":service,"service_code":"gas"]
        if state != "pending" { d["finalized"] = 150 }; return try decode(d)
    }
    private func challenge(_ r: SpyderPayServiceOperation, amount: Int = 1000) throws -> SandboxBankCardChallenge {
        try decode(["challenge_id":invoiceID,"request_id":r.authRequestID.uuidString.lowercased(),"card_id":card,"purpose":"authenticate","state":"verified","currency":"UZS","method":"simulated_3ds_challenge","operation_ref":operation,"amount":amount,"expires_at":200,"attempts_remaining":5,"sandbox":true,"payment_authority":false])
    }
    func testLinkRejectsExternalAndAmbiguousURLs() {
        let prefix = "spiderpay://sandbox/invoice/"
        XCTAssertEqual(SpyderPaySandboxLink.invoiceID(prefix + invoiceID), invoiceID)
        for value in ["https://example.com/"+invoiceID, prefix+invoiceID+"?amount=1", prefix+invoiceID+"/", "spiderpay://production/invoice/"+invoiceID, prefix+"bad"] { XCTAssertNil(SpyderPaySandboxLink.invoiceID(value)) }
    }
    func testPersistedDraftPreservesIDs() throws {
        let r = SpyderPayServiceOperation(card: card, amount: 1000, invoice: try invoice())
        let saved = try JSONDecoder().decode(SpyderPayServiceOperation.self, from: JSONEncoder().encode(r)); try saved.validate()
        XCTAssertEqual(saved.requestID, r.requestID); XCTAssertEqual(saved.authRequestID, r.authRequestID); XCTAssertEqual(saved.invoiceRequestID, r.invoiceRequestID); XCTAssertFalse(saved.canExecute)
    }
    func testOTPAndUnknownResultDoNotMeanPaid() throws {
        var r = SpyderPayServiceOperation(card: card, amount: 1000, invoice: try invoice())
        r.checkout = try checkout(r); r.challenge = try challenge(r); try r.validate(); XCTAssertTrue(r.canExecute); XCTAssertFalse(r.paid)
        r.submitted = true; try r.validate(); XCTAssertFalse(r.canExecute); XCTAssertFalse(r.terminal)
        r.checkout = try checkout(r, state: "paid"); try r.validate(); XCTAssertTrue(r.paid); XCTAssertTrue(r.terminal)
    }
    func testRejectChangedRecipientAndOTPAmount() throws {
        var r = SpyderPayServiceOperation(card: card, amount: 1000, invoice: try invoice())
        r.checkout = try checkout(r, recipient: "other"); XCTAssertThrowsError(try r.validate())
        r.checkout = try checkout(r); r.challenge = try challenge(r, amount: 2000); XCTAssertThrowsError(try r.validate())
    }
    func testRejectRealMoneyAndCancelledNotPaid() throws {
        XCTAssertThrowsError(try SpyderPayServiceOperation(card: card, amount: 1000, invoice: invoice(real: true)).validate())
        var r = SpyderPayServiceOperation(card: card, amount: 1000, invoice: try invoice()); r.checkout = try checkout(r, state: "cancelled"); try r.validate(); XCTAssertTrue(r.terminal); XCTAssertFalse(r.paid)
    }
    func testMandateConsentBindsScheduleAndDoesNotMeanPayment() throws {
        let offer: SandboxRecurringOffer = try decode(["id":invoiceID,"merchant":merchant,"cadence":"weekly","currency":"UZS","ledger":"virtual_bank","amount":1000,"created":100,"sandbox":true,"real_money":false,"service_account_id":service,"service_code":"gas"])
        var r = SpyderPayServiceOperation(card: card, amount: 1000, offer: offer, firstDue: 200, ends: 1000, maxRuns: 3)
        var d: [String: Any] = ["id":operation,"request_id":r.request,"offer_id":invoiceID,"card_id":card,"merchant":merchant,"cadence":"weekly","state":"active","currency":"UZS","ledger":"virtual_bank","amount":1000,"max_runs":3,"max_total":3000,"paid_runs":0,"first_due":200,"next_due":200,"ends":1000,"created":100,"approved":150,"retry_at":0,"sandbox":true,"real_money":false,"service_account_id":service,"service_code":"gas"]
        r.mandate = try decode(d); try r.validate(); XCTAssertTrue(r.terminal); XCTAssertFalse(r.paid)
        d["ends"] = 1100; r.mandate = try decode(d); XCTAssertThrowsError(try r.validate())
    }
}
