#if canImport(CryptoKit)
import Foundation
import CryptoKit

public struct SpyRecipientCard: Sendable {
    public static let magic = Data("SPYKEY1\0".utf8)
    public static let domain = Data("SPY1/recipient-card\0".utf8)
    public let identityID: String
    public let encryptionKey: Data
    public let text: String

    public static func parse(_ text: String, expectedID: String) throws -> Self {
        let encoded = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = expectedID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard encoded.utf8.count == 184, expected.utf8.count == 64,
              expected.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let data = Data(base64Encoded: encoded), data.count == 136,
              data.base64EncodedString() == encoded, Data(data.prefix(8)) == magic else { throw SpyError.malformed }
        let root = data.subdata(in: 8..<40), key = data.subdata(in: 40..<72)
        let actual = root.map { String(format: "%02x", $0) }.joined()
        guard actual == expected, let signing = try? Curve25519.Signing.PublicKey(rawRepresentation: root),
              signing.isValidSignature(data.subdata(in: 72..<136), for: domain + data.prefix(72)),
              let agreement = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key),
              (try? Curve25519.KeyAgreement.PrivateKey().sharedSecretFromKeyAgreement(with: agreement)) != nil else { throw SpyError.authentication }
        return Self(identityID: actual, encryptionKey: key, text: encoded)
    }
}
#endif
