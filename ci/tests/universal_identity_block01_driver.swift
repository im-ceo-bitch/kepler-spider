import Foundation
import SpyderCore
#if canImport(CryptoKit)
import CryptoKit
#endif

// Only the portable binding's error dependency; never used in the application.
enum SpyderIDFailure: Error { case identityMismatch }

struct Fixture: Decodable {
    let request: UniversalDeviceLoginRequest
    let challenge: UniversalDeviceLoginChallenge
    let now_ms: UInt64
    let canonical_hex: String
    let proof: UniversalDeviceLoginProof
    let session: UniversalServiceSessionDescriptor
}

@main struct UniversalIdentityBlock01Driver {
    static func reject(_ message: String, _ action: () throws -> Void) {
        do { try action(); fatalError("accepted " + message) } catch { }
    }
    static func altered<T: Codable>(_ value: T, field: String, value replacement: Any) throws -> T {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        object[field] = replacement
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let f = try JSONDecoder().decode(Fixture.self, from: data)
        let msg = try f.challenge.signingBytes(expected: f.request, nowMS: f.now_ms)
        precondition(msg.map { String(format: "%02x", $0) }.joined() == f.canonical_hex)
        try f.session.validate(for: f.proof, nowMS: f.now_ms)
        #if canImport(CryptoKit)
        func decodeHex(_ s: String) -> Data {
            let chars = Array(s); return Data(stride(from: 0, to: chars.count, by: 2).map {
                UInt8(String(chars[$0...($0+1)]), radix: 16)!
            })
        }
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: decodeHex(f.challenge.device_key))
        precondition(pub.isValidSignature(decodeHex(f.proof.signature), for: msg))
        var changed = msg; changed[changed.startIndex] ^= 1
        precondition(!pub.isValidSignature(decodeHex(f.proof.signature), for: changed))
        #endif
        let corruptions: [(String, Any)] = [
            ("audience","https://id.spyder.ac.evil.example"), ("purpose","document_sign"),
            ("version",2), ("device_key",String(repeating:"a",count:64)),
            ("client_nonce",String(repeating:"b",count:64)), ("nonce", f.request.client_nonce),
            ("nonce","0000"), ("challenge_id","ABC"), ("issued_ms",f.now_ms+1),
            ("expires_ms",f.challenge.issued_ms+120_001), ("expires_ms",f.challenge.issued_ms)
        ]
        for (field, value) in corruptions {
            reject(field) {
                let modified = try altered(f.challenge,field:field,value:value)
                _ = try modified.signingBytes(expected:f.request,nowMS:f.now_ms)
            }
        }
        let other = try UniversalIdentityReference(chainID:f.request.account.chain_id,genesisHash:String(repeating:"f",count:64),identityID:f.request.account.identity_id)
        let wrong = try UniversalDeviceLoginRequest(account:other,deviceKey:f.request.device_key,clientNonce:f.request.client_nonce)
        reject("cross genesis") { try f.challenge.validate(expected:wrong,nowMS:f.now_ms) }
        reject("expiry boundary") { try f.challenge.validate(expected:f.request,nowMS:f.challenge.expires_ms) }
        reject("bad identity shape") { _ = try UniversalIdentityReference(chainID:f.request.account.chain_id,genesisHash:f.request.account.genesis_hash,identityID:"BAD") }
        reject("duplicate scopes") { try altered(f.session,field:"scopes",value:["spaces.read","spaces.read"]).validate(for:f.proof,nowMS:f.now_ms) }
        reject("privileged scope") { try altered(f.session,field:"scopes",value:["pass.read"]).validate(for:f.proof,nowMS:f.now_ms) }
        let signatureDescriptor = try altered(f.session,field:"scopes",value:["signatures.read","signatures.write"])
        reject("signature lease in ordinary device session") { try signatureDescriptor.validate(for:f.proof,nowMS:f.now_ms) }
        try signatureDescriptor.validate(for:f.proof,nowMS:f.now_ms,allowedScopes:UniversalServiceSessionDescriptor.signatureScopes)
        reject("ordinary lease in signature session") { try f.session.validate(for:f.proof,nowMS:f.now_ms,allowedScopes:UniversalServiceSessionDescriptor.signatureScopes) }
        reject("mixed scope family") { try altered(f.session,field:"scopes",value:["signatures.read","spaces.read"]).validate(for:f.proof,nowMS:f.now_ms,allowedScopes:UniversalServiceSessionDescriptor.signatureScopes) }
        reject("wrong session challenge") { try altered(f.session,field:"challenge_id",value:String(repeating:"a",count:32)).validate(for:f.proof,nowMS:f.now_ms) }
        let b = SpyderPersonalBinding(accountID:"legacy-installation",identityID:f.request.account.identity_id)
        let local = SpyderUniversalLocalAccount.resolve(binding:b,persisted:b,authorizedIDs:[b.accountID])
        precondition(local?.rootAccountID == "legacy-installation")
        precondition(local?.identityID == f.request.account.identity_id)
        let projected = try local?.reference(chainID:f.request.account.chain_id,genesis:f.request.account.genesis_hash)
        precondition(projected == f.request.account)
        precondition(SpyderUniversalLocalAccount.resolve(binding:b,persisted:nil,authorizedIDs:[b.accountID]) == nil)
        precondition(SpyderUniversalLocalAccount.resolve(binding:b,persisted:b,authorizedIDs:["different"]) == nil)
        let ticket = SpyderIdentitySessionTicket(epoch:UUID(),rootAccountID:b.accountID,identityID:b.identityID)
        let signed = SpyderUniversalSignedAttempt(proof:f.proof,ticket:ticket,deadline:f.challenge.expires_ms)
        let lease = try SpyderUniversalSessionLease(descriptor:f.session,signedAttempt:signed,currentTicket:ticket,active:true,nowMS:f.now_ms)
        precondition(lease.permits(scope:"spaces.read",currentTicket:ticket,active:true,nowMS:f.now_ms))
        precondition(!lease.permits(scope:"pass.read",currentTicket:ticket,active:true,nowMS:f.now_ms))
        precondition(!lease.permits(scope:"spaces.read",currentTicket:ticket,active:false,nowMS:f.now_ms))
        precondition(!lease.permits(scope:"spaces.read",currentTicket:nil,active:true,nowMS:f.now_ms))
        precondition(!lease.permits(scope:"spaces.read",currentTicket:ticket,active:true,nowMS:f.session.expires_ms))
        reject("stale session response") { _ = try SpyderUniversalSessionLease(descriptor:f.session,signedAttempt:signed,currentTicket:nil,active:true,nowMS:f.now_ms) }
        let reopened = SpyderIdentitySessionTicket(epoch:UUID(),rootAccountID:b.accountID,identityID:b.identityID)
        reject("reopened session") { _ = try SpyderUniversalSessionLease(descriptor:f.session,signedAttempt:signed,currentTicket:reopened,active:true,nowMS:f.now_ms) }
        reject("late exchange response") { _ = try SpyderUniversalSessionLease(descriptor:f.session,signedAttempt:signed,currentTicket:ticket,active:true,nowMS:signed.deadline) }
        print("PASS Universal Identity wire, subject, challenge and local epoch boundaries")
    }
}
