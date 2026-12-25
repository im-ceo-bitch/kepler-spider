import Foundation

/// Wire contract for the existing Ed25519 identity registry. This type contains
/// public information only; a valid shape is not proof of ownership or finality.
/// The genesis is part of the subject, even when two networks use the same key.
public struct UniversalIdentityReference: Codable, Hashable, Sendable {
    public static let version: UInt8 = 1
    public static let supportedChain = "spider-names-devnet-1"
    public static let audience = "https://id.spyder.ac"
    public let chain_id: String
    public let genesis_hash: String
    public let identity_id: String

    public init(chainID: String, genesisHash: String, identityID: String) throws {
        guard chainID == Self.supportedChain, Self.isKey(genesisHash), Self.isKey(identityID) else {
            throw UniversalIdentityError.invalid
        }
        chain_id = chainID; genesis_hash = genesisHash; identity_id = identityID
    }
    private enum CodingKeys: String, CodingKey { case chain_id, genesis_hash, identity_id }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(chainID: values.decode(String.self, forKey: .chain_id),
                      genesisHash: values.decode(String.self, forKey: .genesis_hash),
                      identityID: values.decode(String.self, forKey: .identity_id))
    }
    public static func isKey(_ value: String) -> Bool {
        isHex(value, count: 64) && value.utf8.contains { $0 != 48 }
    }
    static func isHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public enum UniversalIdentityError: Error, Equatable, Sendable {
    case invalid, expired, contextChanged, deviceNotAuthorized, unavailable, replay
}

/// Client-generated, one-attempt request. No local Keychain account ID, seed,
/// email, password, recovery key or access token is a wire field.
public struct UniversalDeviceLoginRequest: Codable, Equatable, Sendable {
    public let version: UInt8
    public let account: UniversalIdentityReference
    public let device_key: String
    public let client_nonce: String

    public init(account: UniversalIdentityReference, deviceKey: String, clientNonce: String) throws {
        guard UniversalIdentityReference.isKey(deviceKey), deviceKey != account.identity_id,
              UniversalIdentityReference.isKey(clientNonce) else { throw UniversalIdentityError.invalid }
        version = UniversalIdentityReference.version
        self.account = account; device_key = deviceKey; client_nonce = clientNonce
    }
    public func validate() throws {
        guard version == UniversalIdentityReference.version else { throw UniversalIdentityError.invalid }
        _ = try Self(account: account, deviceKey: device_key, clientNonce: client_nonce)
    }
}

/// Challenge is data, not a request to sign arbitrary bytes. Only the native
/// sign-in purpose is supported here. Web QR approval, enrollment and document
/// signing use distinct future protocols/domains.
public struct UniversalDeviceLoginChallenge: Codable, Equatable, Sendable {
    public static let maxLifetimeMS: UInt64 = 120_000
    public static let purposeValue = "native_device_signin"
    public let version: UInt8
    public let audience: String
    public let purpose: String
    public let account: UniversalIdentityReference
    public let device_key: String
    public let client_nonce: String
    public let challenge_id: String
    public let nonce: String
    public let issued_ms: UInt64
    public let expires_ms: UInt64

    public func validate(expected request: UniversalDeviceLoginRequest, nowMS: UInt64) throws {
        try request.validate()
        guard version == UniversalIdentityReference.version,
              audience == UniversalIdentityReference.audience, purpose == Self.purposeValue,
              account == request.account, device_key == request.device_key, client_nonce == request.client_nonce,
              UniversalIdentityReference.isHex(challenge_id, count: 32), challenge_id.utf8.contains(where: { $0 != 48 }),
              UniversalIdentityReference.isKey(nonce), nonce != client_nonce,
              expires_ms > issued_ms, expires_ms - issued_ms <= Self.maxLifetimeMS,
              issued_ms <= 9_007_199_254_740_991, expires_ms <= 9_007_199_254_740_991 else {
            throw UniversalIdentityError.invalid
        }
        guard issued_ms <= nowMS, nowMS < expires_ms else { throw UniversalIdentityError.expired }
    }

    /// V1 canonical bytes: domain + version byte + 9 length-prefixed UTF-8
    /// fields (UInt16 BE) + two UInt64 BE epoch milliseconds. JSON serialization
    /// order, whitespace and locale never affect the signature.
    public func signingBytes(expected request: UniversalDeviceLoginRequest, nowMS: UInt64) throws -> Data {
        try validate(expected: request, nowMS: nowMS)
        var data = Data("SPYDER/UNIVERSAL/DEVICE-SIGNIN/V1\0".utf8)
        data.append(version)
        for value in [audience, purpose, account.chain_id, account.genesis_hash, account.identity_id,
                      device_key, client_nonce, challenge_id, nonce] {
            data.append(contentsOf: withUnsafeBytes(of: UInt16(value.utf8.count).bigEndian) { Array($0) })
            data.append(contentsOf: value.utf8)
        }
        for value in [issued_ms, expires_ms] {
            data.append(contentsOf: withUnsafeBytes(of: value.bigEndian) { Array($0) })
        }
        return data
    }

    public static func nowMS() throws -> UInt64 {
        let now = Date().timeIntervalSince1970 * 1_000
        guard now.isFinite, now >= 0, now < 9_007_199_254_740_991 else { throw UniversalIdentityError.invalid }
        return UInt64(now)
    }
}

/// Proof of control of the enrolled device key, not a session grant. Server
/// independently verifies nonce, signature, registry/freshness, then consumes
/// the challenge atomically before issuing a narrow service session.
public struct UniversalDeviceLoginProof: Codable, Equatable, Sendable {
    public let challenge: UniversalDeviceLoginChallenge
    public let signature: String
    public init(challenge: UniversalDeviceLoginChallenge, signature: String) throws {
        guard UniversalIdentityReference.isHex(signature, count: 128) else { throw UniversalIdentityError.invalid }
        self.challenge = challenge; self.signature = signature
    }
}

/// An unprivileged projection of a verified registry response. Only the caller
/// of the Light Node verification may construct this from network status.
/// Never restore it from defaults, an API session, or a profile response.
public struct UniversalRegistryAccess: Equatable, Sendable {
    public let account: UniversalIdentityReference
    public let deviceKey: String
    public let height: UInt64
    public let activeName: String?
    public init(account: UniversalIdentityReference, deviceKey: String, height: UInt64,
                activeName: String?) throws {
        guard UniversalIdentityReference.isKey(deviceKey), deviceKey != account.identity_id else {
            throw UniversalIdentityError.invalid
        }
        if let activeName {
            guard activeName == (try IdentityNetworkOperation.label(activeName)) + ".spyder" else {
                throw UniversalIdentityError.invalid
            }
        }
        self.account = account; self.deviceKey = deviceKey; self.height = height; self.activeName = activeName
    }
}

/// Expected service-session metadata returned by the authenticated exchange.
/// It is NOT a bearer credential or self-verifying authorization. The service
/// remains authoritative for token validation, revocation and object-level ACLs.
/// No scope here authorizes recovery, device enrollment, signing or Pass data.
public struct UniversalServiceSessionDescriptor: Codable, Equatable, Sendable {
    public let version: UInt8
    public let account: UniversalIdentityReference
    public let device_key: String
    public let challenge_id: String
    public let session_id: String
    public let issued_ms: UInt64
    public let expires_ms: UInt64
    public let scopes: [String]

    public static let permittedScopes: Set<String> = ["profile.read", "profile.write", "spaces.read", "spaces.write"]
    public static let signatureScopes: Set<String> = ["signatures.read", "signatures.write"]
    public static let maxLifetimeMS: UInt64 = 900_000

    public func validate(for proof: UniversalDeviceLoginProof, nowMS: UInt64, allowedScopes: Set<String> = UniversalServiceSessionDescriptor.permittedScopes) throws {
        let challenge = proof.challenge
        guard version == UniversalIdentityReference.version,
              account == challenge.account, device_key == challenge.device_key,
              challenge_id == challenge.challenge_id,
              UniversalIdentityReference.isHex(session_id, count: 32), session_id.utf8.contains(where: { $0 != 48 }),
              (allowedScopes == Self.permittedScopes || allowedScopes == Self.signatureScopes),
              !scopes.isEmpty, scopes.count <= allowedScopes.count,
              Set(scopes).count == scopes.count, Set(scopes).isSubset(of: allowedScopes),
              issued_ms >= challenge.issued_ms, issued_ms < challenge.expires_ms,
              expires_ms > issued_ms, expires_ms - issued_ms <= Self.maxLifetimeMS,
              expires_ms <= 9_007_199_254_740_991 else { throw UniversalIdentityError.invalid }
        guard issued_ms <= nowMS, nowMS < expires_ms else { throw UniversalIdentityError.expired }
    }
}
