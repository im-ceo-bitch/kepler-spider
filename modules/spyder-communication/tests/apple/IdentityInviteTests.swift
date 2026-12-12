import Foundation

@main struct IdentityInviteTests {
    static func main() {
        let id = String(repeating: "a", count: 64)
        let invite = SpyderIdentityInvite(name: "Alex.spyder", identity: id)!
        precondition(invite.name == "alex.spyder")
        precondition(SpyderIdentityInvite.parse(invite.link) == invite)
        precondition(SpyderIdentityInvite.parse(invite.url.absoluteString) == invite)
        precondition(SpyderIdentityInvite.parse(" \n" + invite.link + "\n") == invite)
        let invalid = [
            "https://contact/v1?name=alex.spyder&id=\(id)",
            "spyder://evil/v1?name=alex.spyder&id=\(id)",
            "spyder://user@contact/v1?name=alex.spyder&id=\(id)",
            "spyder://contact:443/v1?name=alex.spyder&id=\(id)",
            "spyder://contact/v2?name=alex.spyder&id=\(id)",
            "spyder://contact/v1?name=alex.spyder&id=\(id)#fragment",
            invite.link + "&server=https://example.com",
            invite.link + "&id=\(id)",
            "spyder://contact/v1?id=\(id)&name=alex.spyder",
            "spyder://contact/v1?name=%61lex.spyder&id=\(id)",
            "spyder://contact/v1?name=alex&id=\(id)",
            "spyder://contact/v1?name=admin.spyder&id=\(id)",
            "spyder://contact/v1?name=аlex.spyder&id=\(id)",
            "spyder://contact/v1?name=alex.spyder&id=\(id.uppercased())",
            "spyder://contact/v1?name=alex.spyder&id=123",
            "spyder://invite?code=0123456789ABCDEF01234567",
            String(repeating: "a", count: 257)
        ]
        for raw in invalid { precondition(SpyderIdentityInvite.parse(raw) == nil, "accepted invalid link") }
        precondition(SpyderIdentityInvite(name: "ab", identity: id) == nil)
        precondition(SpyderIdentityInvite(name: "alex", identity: String(repeating: "g", count: 64)) == nil)
        precondition(SpyderInviteLink.code(from: "0123456789ABCDEF01234567") != nil)
        precondition(SpyderInviteLink.code(from: invite.link) == nil)
        let now = Date(timeIntervalSince1970: 1000)
        let pending = SpyderPendingIdentityInvite(invite: invite, now: now)
        precondition(pending.valid(at: now) && pending.valid(at: now.addingTimeInterval(599)))
        precondition(!pending.valid(at: now.addingTimeInterval(600)) && !pending.valid(at: now.addingTimeInterval(-1)))
        print("PASS public identity invite: canonical round trip, strict validation, no legacy overlap")
    }
}
