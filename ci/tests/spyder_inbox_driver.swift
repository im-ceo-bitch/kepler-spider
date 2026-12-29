import Foundation

@main struct InboxDecisions {
    static func main() {
        let filters: [SpyderInboxFilter] = [.all, .archived, .unread, .hidden]
        for flags in 0..<16 {
            let contacts = (flags & 1) != 0
            let archived = (flags & 2) != 0
            let hidden = (flags & 4) != 0
            let unread = (flags & 8) == 0 ? 0 : 3
            let items = filters.filter { $0.includes(contacts: contacts, archived: archived, hidden: hidden, unread: unread) }
            if contacts {
                precondition(items.count == 1)
                precondition(items.contains(.all) != hidden)
                precondition(items.contains(.hidden) == hidden)
            } else {
                precondition(items.contains(.all) != archived)
                precondition(items.contains(.archived) == archived)
                precondition(items.contains(.unread) == (!archived && unread > 0))
                precondition(!items.contains(.hidden))
            }
        }
        for count in [-1, 0, 3, Int.max] {
            precondition(SpyderInboxPolicy.visibleUnread(count, blocked: nil) == 0)
            precondition(SpyderInboxPolicy.visibleUnread(count, blocked: true) == 0)
            precondition(SpyderInboxPolicy.visibleUnread(count, blocked: false) == max(0, count))
        }
        var rows = [SpyderInboxKey]()
        for i in 0..<128 {
            rows.append(.init(id: String(i), name: "user", priority: i == 20, timestamp: i == 60 ? "2026-01-01" : ""))
        }
        let sorted = rows.sorted { $0.precedes($1) }
        precondition(sorted[0].id == "20" && sorted[1].id == "60")
        precondition(sorted == rows.reversed().sorted { $0.precedes($1) })

        for flags in 0..<128 {
            let keep = SpyderInboxPolicy.canKeepRoute(ready: flags & 1 != 0, owner: flags & 2 != 0 ? "owner" : nil,
                currentOwner: flags & 4 != 0 ? "owner" : "other", epoch: flags & 8 != 0 ? 7 : nil,
                currentEpoch: flags & 16 != 0 ? 7 : 8, peer: flags & 32 != 0 ? "peer" : "owner", known: flags & 64 != 0)
            precondition(keep == (flags == 127))
        }
        precondition(SpyderInboxPolicy.nameTerm("  @user.spyder\n") == "user.spyder")
        let family = "👨‍👩‍👧‍👦"
        let text = String(repeating: family, count: 200) + "\n   Нужный  ответ  " + String(repeating: "а", count: 200)
        let excerpt = SpyderInboxPolicy.snippet(text, term: "нужный")
        precondition(excerpt.contains("Нужный ответ") && !excerpt.contains("\n"))
        precondition(excerpt.first == "…" && excerpt.last == "…" && excerpt.count <= 122)
        precondition(SpyderInboxPolicy.snippet(family + "abc", term: "", limit: 1) == family + "…")
        precondition(SpyderInboxPolicy.snippet("", term: "a").isEmpty)
        print("PASS inbox filter, ordering, identity lease and Unicode result excerpts")
    }
}
