import XCTest
import CryptoKit
@testable import Console

final class SpyderSeedRecoveryTests: XCTestCase {
    private let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
    private let other = "legal winner thank year wave sausage worth useful legal winner thank yellow"
    func testDeterminismAndSeparation() throws {
        XCTAssertEqual(try SpyderSeedRecovery.identity(phrase), try SpyderSeedRecovery.identity(phrase.uppercased()))
        XCTAssertNotEqual(try SpyderSeedRecovery.identity(phrase), try SpyderSeedRecovery.identity(other))
        let bytes = try SpyderSeedRecovery.vaultKey(phrase).withUnsafeBytes { Data($0) }
        XCTAssertNotEqual(bytes.map { String(format: "%02x", $0) }.joined(), try SpyderSeedRecovery.identity(phrase))
        XCTAssertThrowsError(try SpyderSeedRecovery.identity("invalid phrase"))
    }
    func testPersonal24WordCompatibility() throws {
        let mnemonic = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
        XCTAssertEqual(try SpyderSeedRecovery.identity(mnemonic), "36a9900ad2acddb5903c2974e3656f042cc524e85b7830e4d8fb006ec19303e1")
        XCTAssertEqual(try WalletVault.makeNewPhrase().split(separator: " ").count, 24)
        XCTAssertEqual(try WalletVault.canonicalPhrase(phrase), phrase)
    }
    func testLocalSearchCommands() {
        XCTAssertEqual(SpyderVaultChatView.searchTerm("Найди мой пароль от Google"), "Google")
        XCTAssertEqual(SpyderVaultChatView.searchTerm("find password for GitHub"), "GitHub")
        XCTAssertEqual(SpyderVaultChatView.searchTerm("Apple"), "Apple")
    }
    func testSeedBackupRoundTripAndTamper() throws {
        var entry = SpyderIDRecord(kind: .passwords)
        entry.title = "Google"; entry.username = "sample@example.com"; entry.password = "test-only-secret"
        let encrypted = try SpyderSeedRecovery.seal([entry], phrase: phrase)
        XCTAssertEqual(try SpyderIDCodec.open(encrypted, key: SpyderSeedRecovery.vaultKey(phrase)), [entry])
        XCTAssertNil(encrypted.range(of: Data(entry.password.utf8)))
        XCTAssertThrowsError(try SpyderIDCodec.open(encrypted, key: SpyderSeedRecovery.vaultKey(other)))
        var tampered = encrypted; tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try SpyderIDCodec.open(tampered, key: SpyderSeedRecovery.vaultKey(phrase)))
        XCTAssertNotEqual(encrypted, try SpyderSeedRecovery.seal([entry], phrase: phrase))
    }
    func testLegacyMigrationKeepsOriginalPhraseAndAddresses() throws {
        let root = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
        let identity = try SpyderSeedRecovery.identity(root)
        let encrypted = try SpyderLegacyWalletMigration.seal(legacy: phrase, label: "Legacy", root: root, expected: identity)
        let restored = try SpyderLegacyWalletMigration.open(encrypted, root: root, expected: identity)
        XCTAssertEqual(restored.phrase, phrase)
        XCTAssertEqual(restored.label, "Legacy")
        XCTAssertEqual(try SpyderAddressDeriver.addresses(phrase: restored.phrase), try SpyderAddressDeriver.addresses(phrase: phrase))
        XCTAssertNil(encrypted.range(of: Data(phrase.utf8)))
        XCTAssertThrowsError(try SpyderLegacyWalletMigration.open(encrypted, root: other, expected: identity))
        XCTAssertThrowsError(try SpyderLegacyWalletMigration.open(encrypted, root: root, expected: String(repeating: "0", count: 64)))
        XCTAssertThrowsError(try SpyderLegacyWalletMigration.open(Data(repeating: 0, count: 16_385), root: root, expected: identity))
        var changed = encrypted; changed[changed.count - 1] ^= 1
        XCTAssertThrowsError(try SpyderLegacyWalletMigration.open(changed, root: root, expected: identity))
        XCTAssertThrowsError(try SpyderLegacyWalletMigration.seal(legacy: root, label: "Wrong kind", root: root, expected: identity))
    }
}
