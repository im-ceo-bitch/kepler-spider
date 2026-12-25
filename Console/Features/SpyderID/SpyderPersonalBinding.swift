import Foundation

/// Public metadata only. A signed credential and authenticated vault owner are authoritative.
struct SpyderPersonalBinding: Codable, Equatable {
    let accountID: String
    let identityID: String
    private static let key = "spyder.personal.root-binding.v1"
    static var saved: Self? { try? read() }
    static func read(defaults: UserDefaults = .standard) throws -> Self? {
        guard let data = defaults.data(forKey: key) else {
            if defaults.object(forKey: key) != nil { throw SpyderIDFailure.identityMismatch }
            return nil
        }
        guard let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else {
            throw SpyderIDFailure.identityMismatch
        }
        return value
    }
    private var isValid: Bool {
        !accountID.isEmpty && identityID.utf8.count == 64 &&
        identityID.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func persist(defaults: UserDefaults = .standard) throws {
        guard isValid else { throw SpyderIDFailure.identityMismatch }
        if let old = try Self.read(defaults: defaults), old != self { throw SpyderIDFailure.identityMismatch }
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }
    static func candidates(accounts: [String], saved: Self?, hasExistingOwner: Bool) throws -> [String] {
        if let saved {
            guard accounts.contains(saved.accountID) else { throw SpyderIDFailure.identityMismatch }
            return [saved.accountID]
        }
        guard !accounts.isEmpty else { throw SpyderIDFailure.identityMismatch }
        // Existing owner: search for its exact seed-derived ID. Otherwise use the first
        // 24-word account in creation order, skipping legacy 12-word accounts.
        // The selected financial account is deliberately not an input.
        return accounts
    }
}

/// Publication guard for a decrypted Pass session. The financial selection is
/// intentionally absent. A first authenticated provisioning may introduce the
/// binding; a legacy session may remain unbound only when no binding exists.
struct SpyderPassOpenTicket {
    let epoch: UUID
    let accounts: [String]
    let initialBinding: SpyderPersonalBinding?

    func permits(epoch: UUID, authorizedIDs: [String], persisted: SpyderPersonalBinding?,
                 returned: SpyderPersonalBinding?, ready: Bool, unlocked: Bool, foreground: Bool) -> Bool {
        guard self.epoch == epoch, ready, unlocked, foreground, !accounts.isEmpty else { return false }
        guard persisted == returned else { return false }
        if let initialBinding, initialBinding != returned { return false }
        if let returned {
            return accounts.contains(returned.accountID) && authorizedIDs.contains(returned.accountID)
        }
        return initialBinding == nil && accounts == authorizedIDs
    }
}

/// In-memory ownership of a pending or published Pass open. This has no
/// effect on the existing on-disk binding/owner record or encryption keys.
struct SpyderPassWalletEpoch {
    private(set) var epoch: UUID?
    mutating func begin(_ current: UUID) { epoch = current }
    /// Only the synchronous, already-verified publication callback may adopt
    /// a new epoch (e.g. first legacy binding). A cancelled open cannot adopt.
    mutating func adopt(initial: UUID, accepted: UUID) -> Bool {
        guard epoch == initial else { return false }
        epoch = accepted
        return true
    }
    func matches(_ current: UUID?) -> Bool {
        guard let current else { return false }
        return epoch == current
    }
    mutating func clear() { epoch = nil }
}
