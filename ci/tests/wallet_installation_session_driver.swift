import Foundation
@main struct SessionDriver {
    static func main() {
        let available: Set<String> = ["primary", "old", "new"]
        func resolved(_ session: Bool?, _ ids: [String], _ selected: String?) -> [String] {
            WalletSessionPolicy.authorizedIDs(session: session, savedIDs: ids, selectedID: selected, availableIDs: available)
        }
        precondition(resolved(nil, [], nil).isEmpty)
        precondition(resolved(false, [], nil).isEmpty)
        precondition(resolved(false, ["primary"], "primary").isEmpty)
        precondition(resolved(nil, ["primary", "old"], "old") == ["primary", "old"])
        precondition(resolved(nil, ["primary"], nil).isEmpty)
        precondition(resolved(true, ["new"], "new") == ["new"])
        precondition(resolved(true, ["old"], "old") == ["old"])
        precondition(resolved(true, ["missing"], "missing").isEmpty)
        precondition(resolved(true, ["old", "old"], "old") == ["old"])
        print("PASS: 9 installation-session scenarios")
        func resumes(_ session: Bool?, _ pending: String?, _ ids: [String], _ selected: String?) -> Bool {
            WalletSessionPolicy.resumesSetup(session: session, pendingID: pending, authorizedIDs: ids, selectedID: selected)
        }
        precondition(resumes(true, "primary", ["primary"], "primary"))
        precondition(!resumes(false, "primary", ["primary"], "primary"))
        precondition(!resumes(nil, "primary", ["primary"], "primary"))
        precondition(!resumes(true, "primary", [], "primary"))
        precondition(!resumes(true, "old", ["primary"], "primary"))
        precondition(!resumes(true, "primary", ["primary", "old"], "primary"))
        precondition(!resumes(true, "primary", ["primary"], "old"))
        precondition(!resumes(true, nil, ["primary"], "primary"))
        precondition(!resumes(true, "", [""], ""))
        for hasWallet in [false, true] {
            for unlocked in [false, true] {
                for pending in [false, true] {
                    let route = WalletSessionPolicy.route(hasWallet: hasWallet, unlocked: unlocked, finishingSetup: pending)
                    let expected: WalletSessionPolicy.Route = !hasWallet ? .onboarding : !unlocked ? .unlock : pending ? .onboarding : .home
                    precondition(route == expected)
                }
            }
        }
        print("PASS: 17 pending-setup and launch-route scenarios")
        precondition(SpyderAccountServicePolicy.financeEnabled(marker: nil))
        precondition(!SpyderAccountServicePolicy.financeEnabled(marker: "primary"))
        precondition(!SpyderAccountServicePolicy.financeEnabled(marker: 1))
        precondition(!SpyderAccountServicePolicy.financeEnabled(marker: ""))
        for ids in [["primary"], ["primary", "other"], ["other"], []] {
            for finishing in [true, false] { for unlocked in [true, false] {
                precondition(SpyderAccountServicePolicy.canDefer(authorizedIDs: ids, rootID: "primary", finishing: finishing, unlocked: unlocked) == (ids == ["primary"] && finishing && unlocked))
            }}
            for ready in [true, false] { for unlocked in [true, false] {
                precondition(SpyderAccountServicePolicy.canActivate(marker: "primary", authorizedIDs: ids, rootID: "primary", ready: ready, unlocked: unlocked) == (ids == ["primary"] && ready && unlocked))
            }}
        }
        for invalid in [nil, "other", "", 1] as [Any?] {
            precondition(!SpyderAccountServicePolicy.canActivate(marker: invalid, authorizedIDs: ["primary"], rootID: "primary", ready: true, unlocked: true))
        }
        precondition(!SpyderAccountServicePolicy.canDefer(authorizedIDs: ["primary"], rootID: nil, finishing: true, unlocked: true))
        precondition(!SpyderAccountServicePolicy.canActivate(marker: "primary", authorizedIDs: ["primary"], rootID: nil, ready: true, unlocked: true))
        print("PASS: 42 optional financial-service scenarios")
        let epoch = UUID()
        let ticket = SpyderIdentitySessionTicket(epoch: epoch, rootAccountID: "primary", identityID: "root-id")
        precondition(ticket.isCurrent(epoch: epoch, rootAccountID: "primary", identityID: "root-id", ready: true, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: UUID(), rootAccountID: "primary", identityID: "root-id", ready: true, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: "other", identityID: "root-id", ready: true, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: "primary", identityID: "other-id", ready: true, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: nil, identityID: nil, ready: true, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: "primary", identityID: "root-id", ready: false, unlocked: true, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: "primary", identityID: "root-id", ready: true, unlocked: false, active: true))
        precondition(!ticket.isCurrent(epoch: epoch, rootAccountID: "primary", identityID: "root-id", ready: true, unlocked: true, active: false))
        print("PASS: 8 stable identity-session scenarios")
    }
}
