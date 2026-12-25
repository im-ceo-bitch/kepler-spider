import Foundation
import SpyderCore

/// Backward-compatible projection. The existing authorized installation binding
/// remains the only local source. A local account UUID is never a Web subject.
/// This reads the original binding; it does not create, migrate or copy secrets.
struct SpyderUniversalLocalAccount: Equatable {
    let rootAccountID: String
    let identityID: String

    static func resolve(binding: SpyderPersonalBinding?, persisted: SpyderPersonalBinding?,
                        authorizedIDs: [String]) -> Self? {
        guard let binding, binding == persisted, authorizedIDs.contains(binding.accountID),
              !binding.accountID.isEmpty, UniversalIdentityReference.isKey(binding.identityID) else { return nil }
        return Self(rootAccountID: binding.accountID, identityID: binding.identityID)
    }

    func reference(chainID: String, genesis: String) throws -> UniversalIdentityReference {
        try UniversalIdentityReference(chainID: chainID, genesisHash: genesis, identityID: identityID)
    }
}

/// The exchange carries the original local epoch, not a newly obtained ticket.
/// Never serialize this wrapper; only its proof belongs on the wire.
struct SpyderUniversalSignedAttempt {
    let proof: UniversalDeviceLoginProof
    let ticket: SpyderIdentitySessionTicket
    let deadline: UInt64
}

/// A response from an authenticated native exchange may be accepted only in
/// the same foreground local identity session that signed the challenge.
/// Actual token handling and server authorization are separate (Block 02).
struct SpyderUniversalSessionLease {
    let descriptor: UniversalServiceSessionDescriptor
    private let ticket: SpyderIdentitySessionTicket

    init(descriptor: UniversalServiceSessionDescriptor, signedAttempt: SpyderUniversalSignedAttempt,
         currentTicket: SpyderIdentitySessionTicket?, active: Bool, nowMS: UInt64,
         allowedScopes: Set<String> = UniversalServiceSessionDescriptor.permittedScopes) throws {
        guard active, currentTicket == signedAttempt.ticket, nowMS < signedAttempt.deadline,
              signedAttempt.ticket.identityID == signedAttempt.proof.challenge.account.identity_id else {
            throw UniversalIdentityError.contextChanged
        }
        try descriptor.validate(for: signedAttempt.proof, nowMS: nowMS, allowedScopes: allowedScopes)
        self.descriptor = descriptor
        self.ticket = signedAttempt.ticket
    }

    func permits(scope: String, currentTicket: SpyderIdentitySessionTicket?, active: Bool, nowMS: UInt64) -> Bool {
        active && currentTicket == ticket && descriptor.issued_ms <= nowMS &&
            nowMS < descriptor.expires_ms && descriptor.scopes.contains(scope)
    }
}
