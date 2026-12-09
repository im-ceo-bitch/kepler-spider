import Foundation
// Linux-only substitute for the shared repository error. The real binding and
// session policy are compiled unchanged; no Keychain/Face ID is simulated.
enum SpyderIDFailure: Error { case identityMismatch }
@main struct Driver {
    static func main() {
        let epoch = UUID(), stale = UUID()
        let root = SpyderPersonalBinding(accountID: "root", identityID: String(repeating: "a", count: 64))
        let other = SpyderPersonalBinding(accountID: "other", identityID: String(repeating: "b", count: 64))
        let conflicting = SpyderPersonalBinding(accountID: "root", identityID: other.identityID)
        let bound = SpyderPassOpenTicket(epoch: epoch, accounts: ["root", "other"], initialBinding: root)
        let new = SpyderPassOpenTicket(epoch: epoch, accounts: ["root", "other"], initialBinding: nil)
        let legacy = SpyderPassOpenTicket(epoch: epoch, accounts: ["legacy"], initialBinding: nil)
        var checked = 0
        // All combinations of session safety, root presence and binding mismatch.
        for ticket in [bound, new, legacy] {
            for current in [epoch, stale] {
                for ids in [["root", "other"], ["other", "root"], ["other"], ["root"], ["legacy"], []] {
                    for persisted in [root, other, conflicting, nil] as [SpyderPersonalBinding?] {
                        for returned in [root, other, conflicting, nil] as [SpyderPersonalBinding?] {
                            for ready in [true, false] { for unlocked in [true, false] { for foreground in [true, false] {
                                var expected = false
                                if current == epoch && ready && unlocked && foreground && persisted == returned {
                                    if ticket.initialBinding == root {
                                        expected = returned == root && ids.contains("root")
                                    } else if ticket.accounts == ["legacy"] {
                                        expected = returned == nil && ids == ["legacy"]
                                    } else if let returned {
                                        expected = ids.contains(returned.accountID)
                                    } else { expected = ids == ticket.accounts }
                                }
                                precondition(ticket.permits(epoch: current, authorizedIDs: ids, persisted: persisted,
                                    returned: returned, ready: ready, unlocked: unlocked, foreground: foreground) == expected)
                                checked += 1
                            } } }
                        }
                    }
                }
            }
        }
        print("PASS: \(checked) Pass account publication scenarios")
    }
}
