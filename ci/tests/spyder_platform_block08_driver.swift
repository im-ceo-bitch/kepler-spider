import Foundation

@main struct PlatformReleaseTests {
    static func main() throws {
        typealias G = SpiderGenesisPolicy
        typealias P = SpyderIdentityProfilePolicy
        precondition(G.destination(pending: "", deferred: "old", authorizedAccount: "new") == .registeredHome)
        precondition(G.destination(pending: "a", deferred: "", authorizedAccount: "a") == .genesis)
        precondition(G.destination(pending: "a", deferred: "a", authorizedAccount: "a") == .localHome)
        precondition(G.destination(pending: "a", deferred: "b", authorizedAccount: "a") == .genesis)
        precondition(G.destination(pending: "a", deferred: "a", authorizedAccount: "b") == .invalid)
        precondition(G.destination(pending: "a", deferred: "a", authorizedAccount: nil) == .invalid)
        let suite = "spyder.block08.tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("isolated defaults unavailable") }
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(!G.registrationPending(defaults: defaults))
        defaults.set("a", forKey: G.pendingKey)
        precondition(G.registrationPending(defaults: defaults))
        defaults.set("a", forKey: G.deferredKey)
        precondition(G.registrationPending(defaults: defaults))
        defaults.set(42, forKey: G.pendingKey)
        precondition(G.registrationPending(defaults: defaults))
        defaults.set("", forKey: G.pendingKey)
        precondition(!G.registrationPending(defaults: defaults))
        let empty = try P.read(account: "a", defaults: defaults)
        let draft = G.Profile(name: "Aziz", domain: "aziz", bio: "Local profile")
        let saved = try P.saveGenesis(account: "a", expected: empty, draft: draft, defaults: defaults)
        precondition(saved == draft)
        do {
            _ = try P.saveGenesis(account: "a", expected: empty, draft: .init(), defaults: defaults)
            fatalError("stale editor overwrote profile")
        } catch P.Failure.conflict {}
        let updated = try P.save(account: "a", expected: draft, name: "Updated", bio: "", defaults: defaults)
        precondition(updated.domain == draft.domain)
        let other = try P.read(account: "b", defaults: defaults)
        precondition(other == empty)
        defaults.set("bad", forKey: G.profileKey(account: "a"))
        do {
            _ = try P.saveGenesis(account: "a", expected: empty, draft: draft, defaults: defaults)
            fatalError("corruption overwritten")
        } catch P.Failure.corrupt {}
        precondition(defaults.string(forKey: G.profileKey(account: "a")) == "bad")
        let ticket = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "a", identityID: "id")
        var lease = SpyderMessengerRuntimeLease()
        precondition(lease.synchronize(ticket))
        guard let run = lease.begin(ticket) else { fatalError("start failed") }
        precondition(!lease.synchronize(ticket))
        precondition(lease.permits(ticket, attempt: run))
        let next = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "a", identityID: "id")
        precondition(lease.synchronize(next))
        precondition(!lease.permits(ticket, attempt: run))
        print("PASS Genesis routing, profile integrity and runtime handoff")
    }
}
