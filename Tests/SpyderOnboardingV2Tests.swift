import XCTest
import WalletCore
@testable import Console

/// Runs on an Apple SDK; does not write to the production Keychain.
final class SpyderOnboardingV2Tests: XCTestCase {
    func testBothSupportedPhraseLengthsAndLocalChecksum() throws {
        for length in [12, 24] {
            let phrase = try WalletVault.makeNewPhrase(wordCount: length)
            XCTAssertEqual(RecoveryInputModel.tokens(phrase).count, length)
            XCTAssertEqual(try WalletVault.canonicalPhrase(phrase), phrase)
            var model = RecoveryInputModel()
            XCTAssertTrue(model.paste(phrase.uppercased().replacingOccurrences(of: " ", with: "\n\t")))
            XCTAssertEqual(model.count, length)
            XCTAssertEqual(model.completePhrase, phrase)
        }
        XCTAssertThrowsError(try WalletVault.makeNewPhrase(wordCount: 15))
        let invalid = Array(repeating: "abandon", count: 12).joined(separator: " ")
        XCTAssertThrowsError(try WalletVault.canonicalPhrase(invalid))
    }

    func testPinnedWalletCoreWordSuggestions() {
        let suggestions = Mnemonic.suggest(prefix: "aban").split(separator: " ")
        XCTAssertTrue(suggestions.contains("abandon"))
        XCTAssertTrue(suggestions.allSatisfy { $0.hasPrefix("aban") })
    }
}
