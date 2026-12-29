import Foundation

/// A decorative mark may move once. No result from this policy authorizes,
/// delays, replaces or hides the route chosen by WalletSessionPolicy.
struct SpyderLaunchMarkPolicy {
    private var available = true

    mutating func claim(active: Bool, enabled: Bool, simple: Bool, seen: Bool, repeatOnLaunch: Bool,
                        reduceMotion: Bool, voiceOver: Bool, lowPower: Bool) -> Bool {
        guard active, available else { return false }
        available = false
        return enabled && !simple && (repeatOnLaunch || !seen) && !reduceMotion && !voiceOver && !lowPower
    }

    mutating func end() { available = false }
}

/// The URL is held only until the authenticated directory takes it. A device
/// lock, a background transition or a change of owner leaves a generic notice.
/// An inactive scene (e.g. Face ID) is not in itself a background transition.
struct SpyderLaunchInvitation: Equatable {
    enum Issue: Equatable { case interrupted, invalid, expired, ownAddress }

    private(set) var issue: Issue?
    private(set) var delivery: UUID?
    private(set) var held = false
    private var pending: SpyderPendingIdentityInvite?
    private var owner: SpyderIdentitySessionTicket?
    var expiresAt: Date? { pending?.expiresAt }
    var waiting: Bool { pending != nil && delivery == nil }

    mutating func receive(_ invite: SpyderIdentityInvite, ticket: SpyderIdentitySessionTicket?, now: Date = Date()) {
        self = Self()
        guard invite.identity.contains(where: { $0 != "0" }) else { discard(.invalid); return }
        pending = SpyderPendingIdentityInvite(invite: invite, now: now)
        reconcile(ticket: ticket, now: now)
    }

    mutating func discard(_ reason: Issue? = nil) {
        self = Self()
        issue = reason
    }

    mutating func interrupt(preview: Bool = false) {
        if pending != nil || preview { discard(.interrupted) }
    }

    mutating func expire(at now: Date = Date()) {
        if let pending, !pending.valid(at: now) { discard(.expired) }
    }

    mutating func reconcile(ticket: SpyderIdentitySessionTicket?, now: Date = Date()) {
        expire(at: now)
        guard let pending else { return }
        if let owner, owner != ticket { discard(.interrupted); return }
        guard let ticket else { return }
        if pending.invite.identity == ticket.identityID { discard(.ownAddress); return }
        owner = ticket
    }

    /// Do not redirect the user out of a different tab they explicitly chose
    /// while the provider was starting. Offer a single action once connected.
    mutating func hold() {
        guard pending != nil else { return }
        delivery = nil
        held = true
    }

    mutating func resume() { held = false }

    mutating func prepare(ticket: SpyderIdentitySessionTicket?, providerOwner: String?,
                          active: Bool, ready: Bool, now: Date = Date()) -> Bool {
        guard let pending else { return false }
        guard pending.valid(at: now) else { discard(.expired); return false }
        guard active else { return false }
        reconcile(ticket: ticket, now: now)
        guard self.pending != nil, !held, ready, let ticket, ticket == owner,
              providerOwner == ticket.identityID else { return false }
        if delivery == nil { delivery = UUID() }
        return true
    }

    func link(for token: UUID, ticket: SpyderIdentitySessionTicket?, providerOwner: String?,
              active: Bool, ready: Bool, now: Date = Date()) -> String? {
        guard active, ready, !held, delivery == token, let ticket, ticket == owner,
              providerOwner == ticket.identityID, let pending, pending.valid(at: now) else { return nil }
        return pending.invite.link
    }

    mutating func consume(_ token: UUID) {
        guard delivery == token else { return }
        discard()
    }
}
