import Foundation

/// Re-run startup after an explicitly requested retry, including after a name
/// claim finalizes without changing the local identity ticket.
struct SpyderMessengerStartupRequest: Hashable {
    let ticket: SpyderIdentitySessionTicket?
    let retry: UUID
}

/// A retry of the same uncommitted draft must reuse its durable journal ID.
/// This in-memory fallback is for controls without an active draft. The
/// composer also persists its ID in the encrypted native journal.
/// Swift String equality is canonical. The journal compares exact UTF-8.
struct SpyderMessengerDraftRetry {
    private var text: String?
    private var id: String?
    mutating func changed(to value: String) {
        if text?.utf8.elementsEqual(value.utf8) != true { text = nil; id = nil }
    }
    mutating func identifier(for value: String) -> String {
        if text?.utf8.elementsEqual(value.utf8) == true, let id { return id }
        let next = UUID().uuidString.lowercased()
        text = value; id = next
        return next
    }
}

/// Routes require a verified provider in the current authenticated session.
/// No wallet balance, selected wallet or financial service flag is involved.
enum SpyderMessengerSessionPolicy {
    static func permits(candidate: Bool, ready: Bool, active: Bool, owner: String?, current: String?, peer: String?, knownPeers: Set<String>) -> Bool {
        guard candidate, ready, active, let owner, !owner.isEmpty, owner == current,
              let peer, !peer.isEmpty, peer != owner else { return false }
        return knownPeers.contains(peer)
    }
}

/// A provider lease identifies both the authenticated wallet session and the
/// particular startup attempt. Reopening the same ID is not the same session.
struct SpyderMessengerRuntimeLease: Equatable {
    private(set) var ticket: SpyderIdentitySessionTicket?
    private(set) var attempt: UUID?

    @discardableResult
    mutating func synchronize(_ next: SpyderIdentitySessionTicket?) -> Bool {
        guard ticket != next else { return false }
        ticket = next; attempt = nil
        return true
    }
    mutating func begin(_ current: SpyderIdentitySessionTicket) -> UUID? {
        guard ticket == current else { return nil }
        let run = UUID(); attempt = run
        return run
    }
    func permits(_ current: SpyderIdentitySessionTicket, attempt run: UUID) -> Bool {
        ticket == current && attempt == run
    }
    func owns(_ current: SpyderIdentitySessionTicket?) -> Bool {
        guard let current else { return false }
        return ticket == current && attempt != nil
    }
    func ownsIdentity(_ identity: String?) -> Bool {
        guard let identity, !identity.isEmpty else { return false }
        return ticket?.identityID == identity && attempt != nil
    }
}
