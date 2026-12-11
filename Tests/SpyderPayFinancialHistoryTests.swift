import Foundation
import XCTest
import SpyderPayKit
#if canImport(Console)
@testable import Console
#endif

final class SpyderPayFinancialHistoryTests: XCTestCase {
    private typealias E = SpyderPayFinancialEntry
    private let a = "00000000-0000-0000-0000-000000000001"
    private let b = "00000000-0000-0000-0000-000000000002"
    private func decode<T: Decodable>(_ value: [String: Any]) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value)) }
    private func row(_ id: String, _ kind: String, _ amount: Int64) throws -> LedgerActivity {
        try decode(["journal_id": id, "kind": kind, "created_at": "2026-12-11T10:00:00.123456+00:00", "currency": "UZS", "amount": amount])
    }
    func testISODateAndInvalidDate() {
        XCTAssertNotNil(E.date("2026-12-11T10:00:00.123456+00:00")); XCTAssertNotNil(E.date("2026-12-11T10:00:00Z")); XCTAssertNil(E.date("unknown"))
    }
    func testSameJournalDistinctAccountsAndDuplicates() throws {
        let x = E.ledger(try row(a, "transfer", -100), account: a), y = E.ledger(try row(a, "transfer", 100), account: b)
        XCTAssertEqual(E.sorted([x,y,x]).count, 2); XCTAssertNil(x.expense); XCTAssertNil(y.expense)
    }
    func testReserveRefundAndUnknownExcluded() throws {
        for kind in ["bank_reserve", "bank_release", "transfer", "merchant_refund", "unknown", "sandbox_credit"] {
            XCTAssertNil(E.ledger(try row(a,kind,-1000), account:a).expense)
        }
        XCTAssertEqual(E.ledger(try row(a,"merchant_payment",-1000),account:a).expense,1000)
    }
    func testTotalsDoNotOverflowInt64() throws {
        let entries = try (0..<20).map { i in E.ledger(try row(String(i),"merchant_payment",-900_000_000_000_000_000), account:a) }
        XCTAssertEqual(E.totals(entries)[.payment], Decimal(string:"18000000000000000000"))
    }
    func testP2POutgoingIncludesFeeAndPendingIsNotExpense() throws {
        let r: SandboxMovementActivity.Entry = try decode(["id":a,"request_id":a,"source_card":a,"target_card":b,"state":"pending","currency":"UZS","ledger":"virtual_bank","amount":1000,"fee":5,"total":1005,"created":100,"expires":200,"sandbox":true,"real_money":false,"direction":"outgoing"])
        let e = E.movement(r); XCTAssertEqual(e.amount,-1005); XCTAssertEqual(e.fee,5); XCTAssertEqual(e.state,"pending"); XCTAssertNil(e.expense)
    }
    func testCardReceiptNetAndCategory() throws {
        let r: SandboxPaymentReceipt = try decode(["id":a,"request_id":a,"invoice_id":b,"card_id":b,"merchant":"test","state":"paid","currency":"UZS","ledger":"virtual_bank","amount":1000,"total":1000,"fee":0,"created":100,"expires":200,"finalized":150,"sandbox":true,"real_money":false,"service_account_id":b,"service_code":"gas","receipt_id":a,"invoice_state":"paid","refunded_total":300,"fiscal":false])
        let e = E.checkout(r); XCTAssertEqual(e.category,.gas); XCTAssertEqual(e.expense,700); XCTAssertEqual(E.totals([e,e])[.gas],700)
    }
    func testDeclinedAutopayNotExpense() {
        let e = E(id:"autopay:1",source:.autopay,category:.internet,date:Date(),amount:-100,state:"declined",reference:a,counterparty:nil,account:nil,invoice:nil,fee:nil,refunded:nil)
        XCTAssertNil(e.expense); XCTAssertTrue(E.totals([e]).isEmpty)
    }
}
