#if SPYDER_MESSENGER_V2
import Foundation
import LocalAuthentication
import Security
import SpyderCore

/// Single-use, process-memory coordinator for a future explicit native sign-in.
/// No requests to a web service occur here. Existing startup and local vault
/// remain independent of the Web backend. Do not retain this across logout.
@MainActor final class SpyderUniversalIdentityCoordinator {
    private struct Attempt {
        let ticket: SpyderIdentitySessionTicket
        let request: UniversalDeviceLoginRequest
        let deadline: UInt64
    }
    private var pending: Attempt?
    private var awaitingExchange: SpyderUniversalSignedAttempt?
    private var lease: SpyderUniversalSessionLease?
    private var generation = UUID()
    private var busy = false

    func cancel() {
        generation = UUID()
        pending = nil
        awaitingExchange = nil
        lease = nil
        // An in-flight authorization must finish/unwind before a new attempt.
    }

    /// Read the public certificate through the existing protected Keychain.
    /// The nonce is generated locally and can be sent to the reviewed endpoint
    /// only when the user initiates a native login (Block 02).
    func begin(wallet: WalletAccess, active: @escaping () -> Bool) async throws -> UniversalDeviceLoginRequest {
        guard !busy, active(), let ticket = wallet.identityTicket else {
            throw UniversalIdentityError.unavailable
        }
        if let previous = pending {
            let now = try UniversalDeviceLoginChallenge.nowMS()
            guard now >= previous.deadline || previous.ticket != ticket else {
                throw UniversalIdentityError.replay
            }
            cancel()
        }
        if let previous = awaitingExchange {
            let now = try UniversalDeviceLoginChallenge.nowMS()
            guard now >= previous.deadline || previous.ticket != ticket else {
                throw UniversalIdentityError.replay
            }
            cancel()
        }
        // Start an explicit new login, discarding any old service lease only.
        cancel()
        busy = true
        let attemptGeneration = generation
        defer { busy = false }
        let network = try SpyderAccountNetwork()
        let keys = try await Task.detached(priority: .userInitiated) { () throws -> (String, String) in
            let context = LAContext(); defer { context.invalidate() }
            guard let cert = try PersonalIdentityStore.unlock(role: .wallet, context: context), cert.verify() else {
                throw UniversalIdentityError.deviceNotAuthorized
            }
            return (cert.identityID, IdentityConsensusPairing.deviceKey(cert))
        }.value
        // Cancellation or a changed/locked session cannot publish a request.
        guard !Task.isCancelled, generation == attemptGeneration,
              keys.0 == ticket.identityID, wallet.isCurrentIdentity(ticket, active: active()) else {
            throw UniversalIdentityError.contextChanged
        }
        let account = try UniversalIdentityReference(chainID: network.chainID, genesisHash: network.genesis,
                                                       identityID: ticket.identityID)
        var random = Data(count: 32)
        let result = random.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, bytes.count, base)
        }
        guard result == errSecSuccess else { throw UniversalIdentityError.unavailable }
        let request = try UniversalDeviceLoginRequest(account: account, deviceKey: keys.1,
                                                       clientNonce: CommunicationDeviceBinding.hex(random))
        let now = try UniversalDeviceLoginChallenge.nowMS()
        pending = Attempt(ticket: ticket, request: request, deadline: now + UniversalDeviceLoginChallenge.maxLifetimeMS)
        return request
    }

    /// Consume the local attempt BEFORE any asynchronous work. Never reuse a
    /// challenge after cancel, expiry, failure or an ambiguous exchange.
    func approve(_ challenge: UniversalDeviceLoginChallenge, wallet: WalletAccess,
                 active: @escaping () -> Bool) async throws -> SpyderUniversalSignedAttempt {
        guard !busy, let attempt = pending else { throw UniversalIdentityError.replay }
        pending = nil
        busy = true
        let attemptGeneration = generation
        defer { busy = false }
        let current: () -> Bool = {
            self.generation == attemptGeneration && !Task.isCancelled &&
                wallet.isCurrentIdentity(attempt.ticket, active: active())
        }
        let now = try UniversalDeviceLoginChallenge.nowMS()
        guard current(), now < attempt.deadline else { throw UniversalIdentityError.contextChanged }
        try challenge.validate(expected: attempt.request, nowMS: now)
        let network = try SpyderAccountNetwork()
        // A real fresh Light Node verification, not a Web status assertion.
        let verified = try await network.universalRegistryAccess(request: attempt.request, stillCurrent: current)
        guard current(), verified.account == attempt.request.account,
              verified.deviceKey == attempt.request.device_key,
              try UniversalDeviceLoginChallenge.nowMS() < attempt.deadline else {
            throw UniversalIdentityError.contextChanged
        }
        let proof = try await PersonalIdentityStore.signUniversalDeviceLogin(challenge, request: attempt.request)
        guard current(), try UniversalDeviceLoginChallenge.nowMS() < attempt.deadline else {
            throw UniversalIdentityError.contextChanged
        }
        let signed = SpyderUniversalSignedAttempt(proof: proof, ticket: attempt.ticket, deadline: attempt.deadline)
        awaitingExchange = signed
        return signed
    }

    /// Only the future pinned HTTPS exchange may supply a descriptor. Consume
    /// the awaiting exchange before validation, including a failed response.
    /// The caller must not store/use a bearer token before this succeeds.
    func acceptSession(_ descriptor: UniversalServiceSessionDescriptor, wallet: WalletAccess,
                       active: Bool, allowedScopes: Set<String> = UniversalServiceSessionDescriptor.permittedScopes) throws {
        guard !busy, let signed = awaitingExchange else { throw UniversalIdentityError.replay }
        awaitingExchange = nil
        lease = nil
        lease = try SpyderUniversalSessionLease(descriptor: descriptor, signedAttempt: signed,
            currentTicket: wallet.identityTicket, active: active, nowMS: UniversalDeviceLoginChallenge.nowMS(), allowedScopes: allowedScopes)
    }

    /// This is a local restriction, never a substitute for server-side ACL and
    /// device revocation checks. A denied scope never authorizes an action.
    func permitsServiceScope(_ scope: String, wallet: WalletAccess, active: Bool) -> Bool {
        guard let lease, let now = try? UniversalDeviceLoginChallenge.nowMS(),
              lease.permits(scope: scope, currentTicket: wallet.identityTicket, active: active, nowMS: now) else {
            return false
        }
        return true
    }
}
#endif
