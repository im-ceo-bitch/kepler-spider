import Foundation

/// Filters apply to the visible inbox and to local history results equally.
/// Hiding a contact does not represent blocking or deleting a conversation.
enum SpyderInboxFilter: Hashable {
    case all, unread, archived, hidden

    func includes(contacts: Bool, archived: Bool, hidden: Bool, unread: Int) -> Bool {
        if contacts { return self == (hidden ? .hidden : .all) }
        switch self {
        case .all: return !archived
        case .unread: return !archived && unread > 0
        case .archived: return archived
        case .hidden: return false
        }
    }
}

struct SpyderInboxKey: Equatable {
    let id: String
    let name: String
    let priority: Bool
    let timestamp: String

    // Verified native timestamps use one ISO 8601 UTC representation. A
    // deterministic final tie-breaker keeps equal rows still across refreshes.
    func precedes(_ other: Self) -> Bool {
        if priority != other.priority { return priority }
        if timestamp != other.timestamp { return timestamp > other.timestamp }
        let order = name.localizedCaseInsensitiveCompare(other.name)
        return order == .orderedSame ? id < other.id : order == .orderedAscending
    }
}

enum SpyderInboxPolicy {
    // No unread activity while the local privacy decision is unavailable.
    static func visibleUnread(_ value: Int, blocked: Bool?) -> Int {
        blocked == false ? max(0, value) : 0
    }

    static func nameTerm(_ raw: String) -> String {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.hasPrefix("@") && term.count > 1 ? String(term.dropFirst()) : term
    }

    static func canKeepRoute(ready: Bool, owner: String?, currentOwner: String?, epoch: Int?,
                             currentEpoch: Int?, peer: String, known: Bool) -> Bool {
        ready && owner != nil && owner == currentOwner && epoch != nil && epoch == currentEpoch &&
            !peer.isEmpty && peer != owner && known
    }

    /// Trim long, multi-line results around the hit without splitting emoji.
    static func snippet(_ text: String, term: String, limit: Int = 120) -> String {
        guard limit > 0 else { return "" }
        let match = term.isEmpty ? nil : text.range(of: term, options: [.caseInsensitive])
        let focus = match?.lowerBound ?? text.startIndex
        let start = text.index(focus, offsetBy: -(limit / 4), limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        let content = text[start..<end].split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + content + (end == text.endIndex ? "" : "…")
    }
}
