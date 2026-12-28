import Foundation

/// Decisions are independent of SwiftUI layout timing and of network status.
enum SpyderConversationPolicy {
    static func followTail(readable: Bool, nearEnd: Bool, dragging: Bool, loadingEarlier: Bool) -> Bool {
        readable && nearEnd && !dragging && !loadingEarlier
    }

    static func grouped(_ previous: Date?, _ current: Date?, sameSender: Bool,
                        calendar: Calendar = .current) -> Bool {
        guard sameSender, let previous, let current,
              calendar.isDate(previous, inSameDayAs: current) else { return false }
        return (0...300).contains(current.timeIntervalSince(previous))
    }

    // Match Rust MAX_TEXT for local storage. Preserve whitespace and unsent
    // oversize edits even when the smaller composer send limit is exceeded.
    static func canStoreDraft(_ text: String) -> Bool { text.utf8.count <= 16 * 1024 }

    static func permitsDraft(_ text: String) -> Bool {
        text.utf8.count <= 10_000 && text.count <= 2_000
    }

    static func anchor(requested: String?, saved: String?, contains: (String) -> Bool) -> String? {
        if let requested, contains(requested) { return requested }
        if let saved, contains(saved) { return saved }
        return nil
    }
}

/// Indexed traversal without copying the whole history into enumerated tuples.
struct SpyderIndexedRows<Item: Identifiable>: RandomAccessCollection {
    struct Row: Identifiable {
        let index: Int
        let value: Item
        var id: Item.ID { value.id }
    }
    private let rows: [Item]
    init(_ rows: [Item]) { self.rows = rows }
    var startIndex: Int { rows.startIndex }
    var endIndex: Int { rows.endIndex }
    subscript(position: Int) -> Row { Row(index: position, value: rows[position]) }
}
