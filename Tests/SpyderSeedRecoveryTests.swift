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
}
