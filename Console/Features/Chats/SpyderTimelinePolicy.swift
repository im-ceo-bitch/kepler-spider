import Foundation

/// A screen-local index of verified IDs. No text or payload is duplicated.
struct SpyderTimelineIndex: Equatable {
    private var offsets: [String: Int] = [:]
    private var unreadOffsets: [Int] = []
    private(set) var firstUnread: String?

    init() {}

    init<Row: Identifiable>(_ rows: [Row], verified: (Row) -> Bool, unread: (Row) -> Bool) where Row.ID == String {
        offsets.reserveCapacity(rows.count)
        for (offset, row) in rows.enumerated() where verified(row) && !row.id.isEmpty {
            offsets[row.id] = offset
            if unread(row) {
                if firstUnread == nil { firstUnread = row.id }
                unreadOffsets.append(offset)
            }
        }
    }

    func contains(_ id: String) -> Bool { offsets[id] != nil }

    // The next SwiftUI render can precede the change callback, e.g. after
    // pagination. Never use an index until the row still matches this ID.
    func row<Row: Identifiable>(_ id: String, in rows: [Row]) -> Row? where Row.ID == String {
        guard let offset = offsets[id], rows.indices.contains(offset), rows[offset].id == id else { return nil }
        return rows[offset]
    }

    enum Landing: Equatable {
        case result(String), resume(String), unread(String), latest
    }

    func landing(requested: String?, saved: String?, showUnread: Bool) -> Landing {
        if let match = SpyderConversationPolicy.anchor(requested: requested, saved: saved, contains: contains) {
            return match == requested ? .result(match) : .resume(match)
        }
        if showUnread, let firstUnread { return .unread(firstUnread) }
        return .latest
    }

    // The affordance describes unread messages below the reader. Never
    // increase it for a receipt, a reloaded page above, or the user's own text.
    func unreadBelow(top: String?, visibleIncoming: Set<String>) -> Int {
        var bottom = top.flatMap { offsets[$0] } ?? -1
        for id in visibleIncoming {
            if let offset = offsets[id] { bottom = max(bottom, offset) }
        }
        guard bottom >= 0 else { return 0 }
        var lo = 0, hi = unreadOffsets.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if unreadOffsets[mid] <= bottom { lo = mid + 1 } else { hi = mid }
        }
        return unreadOffsets.count - lo
    }
}

enum SpyderTimelineSwipe {
    static let distance: CGFloat = 65

    /// Ignore vertical scroll and native back gesture. Distance increases
    /// with the finger, then softens after the action is armed.
    static func travel(horizontal: CGFloat, vertical: CGFloat, fromLeading: CGFloat, rtl: Bool) -> CGFloat {
        let advance = rtl ? -horizontal : horizontal
        guard fromLeading > 24, advance > abs(vertical) * 2 else { return 0 }
        return min(advance, distance) + min(12, max(0, advance - distance) * 0.16)
    }
}
