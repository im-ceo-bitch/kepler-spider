import Foundation
import XCTest
import SpyderPayKit
#if canImport(Console)
@testable import Console
#endif

final class SpyderPayBusinessOperationTests: XCTestCase {
    let desk="00000000-0000-0000-0000-000000000001"
    let invoice="00000000-0000-0000-0000-000000000002"
    func testImmutableRequestRoundTrip() throws {
        let id=UUID();let op=SpyderPayBusinessOperation(kind:.order,request:id,desk:desk,order:id.uuidString.lowercased(),invoice:nil,amount:100,ttl:15)
        try op.validate();let recovered=try JSONDecoder().decode(SpyderPayBusinessOperation.self,from:JSONEncoder().encode(op));XCTAssertEqual(op,recovered)
    }
    func testRejectRefundWithoutInvoice() throws {
        let id=UUID();let op=SpyderPayBusinessOperation(kind:.refund,request:id,desk:desk,order:"original",invoice:nil,amount:100,ttl:15);XCTAssertThrowsError(try op.validate())
    }
    func testRejectNewOrderReference() throws {
        let op=SpyderPayBusinessOperation(kind:.order,request:UUID(),desk:desk,order:"other",invoice:nil,amount:100,ttl:15);XCTAssertThrowsError(try op.validate())
    }
    func testRejectAmountOutOfRange() throws {
        let op=SpyderPayBusinessOperation(kind:.refund,request:UUID(),desk:desk,order:"original",invoice:invoice,amount:1_000_001,ttl:15);XCTAssertThrowsError(try op.validate())
    }
}
