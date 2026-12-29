import Foundation

@main struct TimelineChecks {
    struct Row: Identifiable {
        let id: String
        var verified = true
        var unread = false
    }

    static func index(_ rows: [Row]) -> SpyderTimelineIndex {
        SpyderTimelineIndex(rows, verified: { $0.verified }, unread: { $0.unread })
    }

    static func main() {
        let rows = [Row(id: "older", unread: true), Row(id: "mine"), Row(id: "hidden", verified: false, unread: true),
                    Row(id: "reply", unread: true), Row(id: "read"), Row(id: "next", unread: true)]
        let timeline = index(rows)
        precondition(timeline.landing(requested: "reply", saved: "read", showUnread: true) == .result("reply"))
        precondition(timeline.landing(requested: "hidden", saved: "read", showUnread: true) == .resume("read"))
        precondition(timeline.landing(requested: nil, saved: "deleted", showUnread: true) == .unread("older"))
        precondition(timeline.landing(requested: nil, saved: nil, showUnread: false) == .latest)
        precondition(index([]).landing(requested: "missing", saved: nil, showUnread: true) == .latest)
        precondition(timeline.row("reply", in: rows)?.id == "reply")
        precondition(timeline.row("hidden", in: rows) == nil)
        precondition(timeline.row("reply", in: [Row(id: "inserted")] + rows) == nil)
        precondition(timeline.row("next", in: Array(rows.dropLast())) == nil)
        precondition(timeline.unreadBelow(top: nil, visibleIncoming: []) == 0)
        precondition(timeline.unreadBelow(top: "older", visibleIncoming: ["mine"]) == 2)
        precondition(timeline.unreadBelow(top: "mine", visibleIncoming: ["reply", "gone"]) == 1)
        precondition(timeline.unreadBelow(top: "reply", visibleIncoming: ["next"]) == 0)
        precondition(timeline.unreadBelow(top: "next", visibleIncoming: []) == 0)

        let large = (0..<2048).map { Row(id: String($0), verified: $0 % 7 != 0, unread: $0 % 3 == 1) }
        let full = index(large)
        for i in stride(from: 1, to: large.count, by: 5) where large[i].verified {
            let end = min(i + 8, large.count - 1)
            let visible = large[i...end].filter { $0.verified && $0.unread }
            let expected = large[(end + 1)...].filter { $0.verified && $0.unread }.count
            precondition(full.unreadBelow(top: large[i].id, visibleIncoming: Set(visible.map(\.id))) == expected)
        }

        for rtl in [true, false] {
            let sign: CGFloat = rtl ? -1 : 1
            func drag(_ x: CGFloat, _ y: CGFloat = 0, _ start: CGFloat = 48) -> CGFloat {
                SpyderTimelineSwipe.travel(horizontal: x * sign, vertical: y, fromLeading: start, rtl: rtl)
            }
            precondition(drag(110, 0, 5) == 0 && drag(-90) == 0)
            precondition(drag(65, 52) == 0 && drag(65, -52) == 0)
            precondition(drag(50) < SpyderTimelineSwipe.distance)
            precondition(drag(65) == SpyderTimelineSwipe.distance)
            precondition(drag(72) > 65 && drag(72) < 72 && drag(700) == 77)
        }
        print("PASS conversation anchors, unread counts, stale page isolation and directional reply")
    }
}
