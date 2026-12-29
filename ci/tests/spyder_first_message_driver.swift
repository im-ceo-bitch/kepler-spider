import Foundation

@main struct FirstMessageTests {
    static func main() {
        let owner = String(repeating: "a", count: 64)
        let peer = String(repeating: "b", count: 64)
        let moderator = String(repeating: "c", count: 64)
        let input = "é  👋 "
        let tap = SpyderFirstSendIntent(owner: owner, peer: peer, epoch: 7, text: input, reply: "abc")
        func matches(_ o: String?, _ p: String, _ e: Int?, _ s: String, _ r: String?, _ v: Bool) -> Bool {
            tap.matches(owner: o, peer: p, epoch: e, text: s, reply: r, visible: v)
        }
        precondition(matches(owner, peer, 7, input, "abc", true))
        precondition(!matches(nil, peer, 7, input, "abc", true))
        precondition(!matches(moderator, peer, 7, input, "abc", true))
        precondition(!matches(owner, moderator, 7, input, "abc", true))
        precondition(!matches(owner, peer, nil, input, "abc", true))
        precondition(!matches(owner, peer, 8, input, "abc", true))
        precondition(!matches(owner, peer, 7, input, nil, true))
        precondition(!matches(owner, peer, 7, input, "abc", false))
        precondition(!matches(owner, peer, 7, input + "!", "abc", true))
        precondition(!matches(owner, peer, 7, input.decomposedStringWithCanonicalMapping, "abc", true))
        let selfTap = SpyderFirstSendIntent(owner: owner, peer: owner, epoch: 7, text: input, reply: nil)
        precondition(!selfTap.matches(owner: owner, peer: owner, epoch: 7, text: input, reply: nil, visible: true))
        var retry = SpyderMessengerDraftRetry()
        let first = retry.identifier(for: input)
        precondition(first == retry.identifier(for: input))
        retry.changed(to: "changed")
        precondition(first != retry.identifier(for: input))
        let sender = SpyderIdentityInvite(name: "anna", identity: peer)!
        let staff = SpyderIdentityInvite(name: "review", identity: moderator)!
        func resolved(_ raw: String?) -> SpyderIdentityInvite? {
            SpyderReportReason.moderator(configured: raw, owner: owner, target: peer)
        }
        precondition(resolved(staff.link) == staff)
        precondition(resolved(nil) == nil && resolved(sender.link) == nil)
        precondition(resolved(staff.link + "&text=payload") == nil)
        precondition(resolved(staff.link.replacingOccurrences(of: moderator, with: owner)) == nil)
        precondition(resolved(staff.link.replacingOccurrences(of: moderator, with: String(repeating: "0", count: 64))) == nil)
        precondition(resolved("https://review.example") == nil)
        for reason in SpyderReportReason.allCases {
            let payload = reason.summary(for: sender)
            precondition(payload == "Spyder / report\nReason: \(reason.rawValue)\nName: anna.spyder\nPublic ID: \(peer)")
        }
        print("PASS first send intent and report scope")
    }
}
