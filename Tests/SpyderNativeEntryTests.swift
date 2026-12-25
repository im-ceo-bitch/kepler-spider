import XCTest
import Foundation
@testable import Console

final class SpyderNativeEntryTests: XCTestCase {
    func testExistingUserCannotSelectNewLocalIdentity() {
        XCTAssertTrue(SpyderEntryIntent.create.permits(.localCreate))
        XCTAssertFalse(SpyderEntryIntent.existing.permits(.localCreate))
        for intent in [SpyderEntryIntent.create, .existing] {
            for method in SpyderBrowserAuthMethod.allCases {
                XCTAssertTrue(intent.permits(.browser(method)))
            }
            XCTAssertTrue(intent.permits(.storedKey))
            XCTAssertTrue(intent.permits(.recoveryWords))
        }
    }

    func testExactCallbackRejectsWrongStateAndDuplicatedCode() throws {
        let state = String(repeating: "a", count: 43)
        let code = String(repeating: "b", count: 43)
        let start = Date(timeIntervalSince1970: 1000)
        let callback = SpyderBrowserAuthPolicy.callback
        let valid = try XCTUnwrap(URL(string: callback + "?code=" + code + "&state=" + state))
        XCTAssertEqual(try SpyderBrowserAuthPolicy.code(from: valid, state: state, started: start, now: start.addingTimeInterval(1)), code)
        XCTAssertThrowsError(try SpyderBrowserAuthPolicy.code(from: valid, state: String(repeating: "x", count: 43), started: start, now: start))
        XCTAssertThrowsError(try SpyderBrowserAuthPolicy.code(from: valid, state: state, started: start, now: start.addingTimeInterval(300)))
        let duplicate = try XCTUnwrap(URL(string: valid.absoluteString + "&code=" + code))
        XCTAssertThrowsError(try SpyderBrowserAuthPolicy.code(from: duplicate, state: state, started: start, now: start))
    }

    func testServiceGrantCannotCarryWriteOrWrongPurpose() throws {
        let state = String(repeating: "a", count: 43)
        let exchange = SpyderBrowserExchange(method: .email, code: String(repeating: "b", count: 43),
                                             code_verifier: String(repeating: "c", count: 43), state: state)
        func grant(scopes: [String], purpose: String = "native_service_signin", expires: UInt64 = 2000) throws -> SpyderBrowserServiceGrant {
            let value: [String: Any] = [
                "version": 1, "audience": SpyderBrowserAuthPolicy.origin, "purpose": purpose,
                "method": "email", "state": state, "kind": "draft", "linked_account": NSNull(),
                "issued_ms": 1000, "expires_ms": expires, "scopes": scopes,
                "access_token": String(repeating: "d", count: 48), "token_type": "Bearer"
            ]
            return try JSONDecoder().decode(SpyderBrowserServiceGrant.self, from: JSONSerialization.data(withJSONObject: value))
        }
        XCTAssertNoThrow(try grant(scopes: ["profile.read", "spaces.read"]).validate(expected: exchange, now: 1001))
        XCTAssertThrowsError(try grant(scopes: ["profile.write"]).validate(expected: exchange, now: 1001))
        XCTAssertThrowsError(try grant(scopes: ["profile.read", "profile.read"]).validate(expected: exchange, now: 1001))
        XCTAssertThrowsError(try grant(scopes: ["profile.read"], purpose: "device_enrollment").validate(expected: exchange, now: 1001))
        XCTAssertThrowsError(try grant(scopes: ["profile.read"], expires: 1000).validate(expected: exchange, now: 1001))
    }
}
