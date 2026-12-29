import Foundation

@main struct Driver {
    static func main() {
        let ids: [String?] = [nil, "", "owner", "peer", "other"]
        var count = 0
        for candidate in [true,false] { for ready in [true,false] { for active in [true,false] {
            for owner in ids { for current in ids { for peer in ids { for known: Set<String> in [[],["owner"],["peer"],["other"],["peer","other"]] {
                let expected = candidate && ready && active && owner == current && ["owner","peer","other"].contains(owner ?? "") && owner != peer && ["owner","peer","other"].contains(peer ?? "") && known.contains(peer ?? "")
                precondition(SpyderMessengerSessionPolicy.permits(candidate: candidate, ready: ready, active: active, owner: owner, current: current, peer: peer, knownPeers: known) == expected)
                count += 1
            }}}}
        }}}
        var draft = SpyderMessengerDraftRetry()
        let original = draft.identifier(for: "hello")
        precondition(UUID(uuidString: original) != nil)
        precondition(draft.identifier(for: "hello") == original)
        draft.changed(to: "hello"); precondition(draft.identifier(for: "hello") == original)
        draft.changed(to: "changed"); let changed = draft.identifier(for: "changed"); precondition(changed != original)
        draft.changed(to: "hello"); precondition(draft.identifier(for: "hello") != original)
        let accented = draft.identifier(for: "É")
        let decomposed = "E\u{0301}"
        precondition("É" == decomposed)
        let distinct = draft.identifier(for: decomposed)
        precondition(distinct != accented)
        draft.changed(to: "É")
        precondition(draft.identifier(for: decomposed) != distinct)
        let epoch = UUID(); let ticket = SpyderIdentitySessionTicket(epoch: epoch, rootAccountID: "root", identityID: "owner")
        let request = SpyderMessengerStartupRequest(ticket: ticket, retry: UUID())
        precondition(request == SpyderMessengerStartupRequest(ticket: ticket, retry: request.retry))
        precondition(request != SpyderMessengerStartupRequest(ticket: ticket, retry: UUID()))
        precondition(request != SpyderMessengerStartupRequest(ticket: nil, retry: request.retry))
        print("PASS \(count) candidate route combinations, 8 draft ID checks, 3 startup retry checks")
    }
}
