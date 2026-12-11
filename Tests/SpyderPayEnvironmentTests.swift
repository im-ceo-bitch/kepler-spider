import Foundation
import XCTest
@testable import Console

final class SpyderPayEnvironmentTests: XCTestCase {
    func testSlotsRejectSharedIdentityAndRebinding() {
        var slots = SpyderPayTestSlots()
        XCTAssertFalse(slots.bind("", to: .a))
        XCTAssertTrue(slots.bind("alice-hash", to: .a))
        XCTAssertFalse(slots.bind("alice-hash", to: .b))
        XCTAssertTrue(slots.bind("bob-hash", to: .b))
        XCTAssertFalse(slots.bind("bob-hash", to: .a))
        XCTAssertFalse(slots.bind("another-hash", to: .a))
        XCTAssertTrue(slots.bind("alice-hash", to: .a))
    }
    func testMerchantSlotRoleIsolation() {
        XCTAssertTrue(SpyderPayTestSlot.merchant.accepts(role:"merchant"))
        XCTAssertFalse(SpyderPayTestSlot.merchant.accepts(role:"customer"))
        XCTAssertTrue(SpyderPayTestSlot.a.accepts(role:"customer"))
        XCTAssertFalse(SpyderPayTestSlot.b.accepts(role:"merchant"))
        var slots=SpyderPayTestSlots()
        XCTAssertTrue(slots.bind("alice",to:.a))
        XCTAssertFalse(slots.bind("alice",to:.merchant))
        XCTAssertTrue(slots.bind("shop",to:.merchant))
    }
    func testPayLanguageSelection() {
        XCTAssertEqual(SpyderPayLanguage.allCases.map(\.rawValue), ["ru", "uz", "en"])
        XCTAssertEqual(SpyderPayLanguage.uz.text("Да", "Ha", "Yes"), "Ha")
        XCTAssertEqual(SpyderPayTab.transfer.title(in: .en), "Transfers")
    }
    func testVaultRejectsExpiredToken() async throws {
        let vault = SpyderPayTokenVault()
        await vault.set("test", expires: 1)
        do { _ = try await vault.read(); XCTFail("Expired token accepted") } catch { }
        await vault.set("test", expires: Int64(Date().timeIntervalSince1970) + 60)
        let token = try await vault.read()
        XCTAssertEqual(token, "test")
        await vault.set(nil)
        do { _ = try await vault.read(); XCTFail("Cleared token accepted") } catch { }
    }
}
