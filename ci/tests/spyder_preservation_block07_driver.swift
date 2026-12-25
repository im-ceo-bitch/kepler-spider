import Foundation
// Standalone policy test: no Apple vault implementation is linked.
enum SpyderIDFailure: Error { case identityMismatch }

@main struct Driver {
    static func main() {
        let first = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "root-a", identityID: "alice")
        let reopened = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "root-a", identityID: "alice")
        let other = SpyderIdentitySessionTicket(epoch: UUID(), rootAccountID: "root-b", identityID: "bob")
        let differentRoot = SpyderIdentitySessionTicket(epoch: first.epoch, rootAccountID: "root-b", identityID: "alice")
        var lease = SpyderMessengerRuntimeLease()
        precondition(!lease.synchronize(nil))
        precondition(!lease.owns(nil) && !lease.ownsIdentity(nil))
        precondition(lease.begin(first) == nil)
        precondition(lease.synchronize(first))
        precondition(!lease.owns(first))
        let run = lease.begin(first)!
        precondition(lease.owns(first) && lease.ownsIdentity("alice"))
        precondition(!lease.owns(reopened) && !lease.owns(other) && !lease.owns(differentRoot) && !lease.owns(nil))
        precondition(!lease.synchronize(first) && lease.permits(first, attempt: run))
        let retry = lease.begin(first)!
        precondition(retry != run && !lease.permits(first, attempt: run) && lease.permits(first, attempt: retry))
        precondition(lease.synchronize(reopened))
        precondition(!lease.permits(first, attempt: retry) && !lease.owns(reopened))
        let reopenedRun = lease.begin(reopened)!
        precondition(lease.permits(reopened, attempt: reopenedRun) && !lease.permits(first, attempt: reopenedRun))
        precondition(lease.synchronize(other))
        let otherRun = lease.begin(other)!
        precondition(!lease.permits(reopened, attempt: reopenedRun) && !lease.ownsIdentity("alice"))
        precondition(lease.permits(other, attempt: otherRun) && lease.ownsIdentity("bob"))
        precondition(lease.synchronize(nil))
        precondition(!lease.permits(other, attempt: otherRun) && !lease.owns(other) && !lease.ownsIdentity("bob"))
        precondition(!lease.synchronize(nil))

        var pass = SpyderPassWalletEpoch()
        precondition(!pass.matches(nil) && !pass.matches(first.epoch))
        precondition(!pass.adopt(initial: first.epoch, accepted: reopened.epoch))
        pass.begin(first.epoch)
        precondition(pass.matches(first.epoch) && !pass.matches(reopened.epoch))
        // First verified binding changes the epoch atomically.
        precondition(pass.adopt(initial: first.epoch, accepted: reopened.epoch))
        precondition(pass.matches(reopened.epoch) && !pass.matches(first.epoch))
        precondition(!pass.adopt(initial: first.epoch, accepted: other.epoch))
        pass.clear()
        precondition(!pass.adopt(initial: reopened.epoch, accepted: other.epoch))
        precondition(!pass.matches(reopened.epoch) && !pass.matches(nil))
        pass.begin(other.epoch)
        precondition(pass.adopt(initial: other.epoch, accepted: other.epoch))
        precondition(pass.matches(other.epoch))
        pass.clear()
        precondition(!pass.matches(other.epoch))
        print("PASS runtime ownership, retry, reopen, identity switch, stale completion, Pass first binding and lock")
    }
}
