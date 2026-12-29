import Foundation

@main struct NativeLaunchTests {
    private static func checkMark() {
        for mask in 0..<256 {
            func flag(_ index: Int) -> Bool { (mask & (1 << index)) != 0 }
            var mark = SpyderLaunchMarkPolicy()
            let result = mark.claim(active: flag(0), enabled: flag(1), simple: flag(2), seen: flag(3), repeatOnLaunch: flag(4),
                                    reduceMotion: flag(5), voiceOver: flag(6), lowPower: flag(7))
            let expected = flag(0) && flag(1) && !flag(2) && (!flag(3) || flag(4)) && !flag(5) && !flag(6) && !flag(7)
            precondition(result == expected)
            // A new tab, unlock or accessibility setting change cannot replay the mark.
            let again = mark.claim(active: true, enabled: true, simple: false, seen: false, repeatOnLaunch: true,
                                   reduceMotion: false, voiceOver: false, lowPower: false)
            precondition(again == !flag(0))
        }
        var paused = SpyderLaunchMarkPolicy()
        paused.end()
        precondition(!paused.claim(active: true, enabled: true, simple: false, seen: false, repeatOnLaunch: true,
                                   reduceMotion: false, voiceOver: false, lowPower: false))
    }

    private static func checkInvitations() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let owner = String(repeating: "a", count: 64)
        let peer = String(repeating: "b", count: 64)
        let another = String(repeating: "c", count: 64)
        let alice = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "root", identityID: owner)
        let renewed = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "root", identityID: owner)
        let replaced = SpyderIdentitySessionTicket(epoch: alice.epoch, rootAccountID: "root2", identityID: owner)
        let switched = SpyderIdentitySessionTicket(epoch: alice.epoch, rootAccountID: "root", identityID: another)
        let bob = SpyderIdentityInvite(name: "bob", identity: peer)!
        let carol = SpyderIdentityInvite(name: "carol", identity: another)!
        var state = SpyderLaunchInvitation()
        state.receive(bob, ticket: nil, now: start)
        precondition(state.waiting && state.delivery == nil)
        precondition(!state.prepare(ticket: nil, providerOwner: owner, active: true, ready: true, now: start))
        precondition(!state.prepare(ticket: alice, providerOwner: owner, active: false, ready: true, now: start))
        precondition(!state.prepare(ticket: alice, providerOwner: owner, active: true, ready: false, now: start))
        precondition(!state.prepare(ticket: alice, providerOwner: another, active: true, ready: true, now: start))
        // A shortcut or deliberate tab selection must win over a late network response.
        state.hold()
        precondition(!state.prepare(ticket: alice, providerOwner: owner, active: true, ready: true, now: start))
        state.resume()
        precondition(state.prepare(ticket: alice, providerOwner: owner, active: true, ready: true, now: start))
        let first = state.delivery!
        precondition(state.link(for: first, ticket: alice, providerOwner: owner, active: false, ready: true, now: start) == nil)
        precondition(state.link(for: first, ticket: alice, providerOwner: owner, active: true, ready: false, now: start) == nil)
        precondition(state.link(for: first, ticket: alice, providerOwner: another, active: true, ready: true, now: start) == nil)
        precondition(state.link(for: first, ticket: alice, providerOwner: owner, active: true, ready: true, now: start) == bob.link)
        for stale in [renewed, switched, replaced, nil] {
            var copy = state
            precondition(copy.link(for: first, ticket: stale, providerOwner: owner, active: true, ready: true, now: start) == nil)
            copy.reconcile(ticket: stale, now: start)
            precondition(copy.issue == .interrupted && copy.delivery == nil && copy.expiresAt == nil)
        }
        for time in [start.addingTimeInterval(-1), start.addingTimeInterval(600)] {
            var copy = state
            precondition(copy.link(for: first, ticket: alice, providerOwner: owner, active: true, ready: true, now: time) == nil)
            copy.expire(at: time)
            precondition(copy.issue == .expired && copy.expiresAt == nil && copy.delivery == nil)
        }
        state.receive(carol, ticket: alice, now: start)
        precondition(state.prepare(ticket: alice, providerOwner: owner, active: true, ready: true, now: start))
        let second = state.delivery!
        state.consume(first)
        precondition(first != second && state.link(for: second, ticket: alice, providerOwner: owner,
                                                   active: true, ready: true, now: start) == carol.link)
        state.consume(second)
        precondition(state == SpyderLaunchInvitation())
        state.interrupt()
        precondition(state.issue == nil)
        state.interrupt(preview: true)
        precondition(state.issue == .interrupted && state.expiresAt == nil)
        state.receive(bob, ticket: nil, now: start)
        state.interrupt()
        precondition(state.issue == .interrupted && state.expiresAt == nil)
        state.receive(SpyderIdentityInvite(name: "alice", identity: owner)!, ticket: alice, now: start)
        precondition(state.issue == .ownAddress && state.expiresAt == nil)
        state.receive(SpyderIdentityInvite(name: "nobody", identity: String(repeating: "0", count: 64))!, ticket: nil, now: start)
        precondition(state.issue == .invalid && state.expiresAt == nil)
    }

    static func main() {
        checkMark()
        checkInvitations()
        print("PASS 256 launch configurations and invitation lifecycle")
    }
}
