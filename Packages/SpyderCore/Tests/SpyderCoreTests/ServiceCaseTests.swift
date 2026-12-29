import CryptoKit
import XCTest
@testable import SpyderCore

final class ServiceCaseTests: XCTestCase {
    func testOnlyTheCurrentRootSignsDeletion() throws {
        let words = try PersonalIdentity.generatePhrase()
        let owner = try PersonalIdentity.identityID(words)
        let origin = "https://support.spyder.ac"
        let id = String(repeating: "a", count: 32)
        let action = try SpyderCaseRequest(origin: origin, action: "delete", owner: owner, id: id)
        let packet = try PersonalIdentityStore.signAccountDeletion(action, phrase: words)
        XCTAssertEqual(packet["device"], "-")
        XCTAssertEqual(packet["certificate"], "-")
        let time = try XCTUnwrap(packet["time"].flatMap(Int64.init))
        let (message, fields) = try action.fields(device: "-", certificate: "-", seconds: time)
        XCTAssertEqual(packet.filter { $0.key != "signature" }, fields)
        let key = try PersonalIdentity.root(words)
        let signature = try key.signature(for: message)
        XCTAssertEqual(IdentityConsensusPairing.hex(signature), packet["signature"])
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: message))
        XCTAssertThrowsError(try PersonalIdentityStore.signAccountDeletion(action, phrase: PersonalIdentity.generatePhrase()))
        let status = try SpyderCaseRequest(origin: origin, action: "status", owner: owner, id: id)
        XCTAssertThrowsError(try PersonalIdentityStore.signAccountDeletion(status, phrase: words))
    }
}
