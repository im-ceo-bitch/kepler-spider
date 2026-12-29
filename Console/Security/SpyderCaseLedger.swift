import Foundation

enum SpyderCaseError: Error {
    case unavailable, invalidReceipt, full, missing, conflict, failed, busy
}

struct SpyderCaseReceipt: Codable, Equatable, Sendable {
    let id: String
    let kind: String
    let state: String
    let updated: Int64

    var closed: Bool { ["deleted", "resolved", "declined"].contains(state) }

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.contains(where: { $0 != "0" }) &&
        id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func accepts(_ expectedID: String?, kind expected: String) -> Bool {
        guard kind == expected, id == (expectedID ?? id), Self.validID(id), updated > 0 else { return false }
        switch kind {
        case "report": return ["received","reviewing","declined","resolved"].contains(state)
        case "delete": return ["received","reviewing","declined","deleted"].contains(state)
        default: return false
        }
    }

    static func decode(_ data: Data, expectedID: String?, kind: String) throws -> Self {
        guard data.count <= 1024,
              let object = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              Set(object.keys) == ["id","kind","state","updated"],
              let row = try? JSONDecoder().decode(Self.self, from: data), row.accepts(expectedID, kind: kind)
        else { throw SpyderCaseError.invalidReceipt }
        return row
    }
}

/// Scoped to one service and one identity. No keys, tokens, message content,
/// signatures, raw public IDs, report targets or reasons are retained.
struct SpyderCaseLedger: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: String
        let kind: String
        let match: String
        let created: Int64
        var receipt: SpyderCaseReceipt?
    }
    private(set) var entries: [Entry] = []
    private static let lifetime: Int64 = 30 * 86400

    mutating func trim(now: Int64) {
        entries.removeAll { row in
            if let result = row.receipt {
                return result.closed && result.updated < now - Self.lifetime
            }
            return row.kind == "report" && row.created < now - Self.lifetime
        }
    }

    func openID(kind: String, match: String) -> String? {
        if kind == "delete" {
            guard let latest = entries.first(where: { $0.kind == kind }), latest.receipt?.closed != true else { return nil }
            return latest.id
        }
        return entries.first { $0.kind == kind && $0.match == match && $0.receipt?.closed != true }?.id
    }

    mutating func reserve(kind: String, match: String, id: String, now: Int64) throws {
        trim(now: now)
        guard ["report", "delete"].contains(kind), SpyderCaseReceipt.validID(id), !match.isEmpty,
              !entries.contains(where: { $0.id == id }), openID(kind: kind, match: match) == nil
        else { throw SpyderCaseError.conflict }
        // Reserve capacity for account control even with many abuse reports.
        guard entries.count < 256 || kind == "delete" else { throw SpyderCaseError.full }
        entries.insert(.init(id: id, kind: kind, match: match, created: now), at: 0)
    }

    mutating func record(_ reply: SpyderCaseReceipt, restoring: Bool = false) throws {
        if restoring {
            guard reply.accepts(nil, kind: "delete"),
                  !entries.contains(where: { $0.id == reply.id && $0.kind != "delete" }) else {
                throw SpyderCaseError.invalidReceipt
            }
            // A newer request on a second device supersedes stale open and
            // uncertain attempts. Never promote the older ID on a later retry.
            let found = entries.first { $0.id == reply.id }
            entries.removeAll { $0.kind == "delete" && ($0.receipt?.closed != true || $0.id == reply.id) }
            entries.insert(found ?? .init(id: reply.id, kind: "delete", match: "delete", created: reply.updated), at: 0)
        }
        guard let index = entries.firstIndex(where: { $0.id == reply.id }),
              reply.accepts(entries[index].id, kind: entries[index].kind) else { throw SpyderCaseError.invalidReceipt }
        if let old = entries[index].receipt {
            guard old.updated <= reply.updated, !old.closed || old == reply,
                  old.state != "reviewing" || reply.state != "received" else { throw SpyderCaseError.invalidReceipt }
        }
        entries[index].receipt = reply
    }

    // Only a user-initiated lookup of an exact ID may retire an old
    // unconfirmed row. An absent result is never evidence of deletion.
    mutating func retireMissing(id: String, now: Int64) {
        entries.removeAll { row in
            row.id == id && (row.receipt?.updated ?? row.created) <= now - Self.lifetime
        }
    }

    func validated() throws -> Self {
        guard Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ row in
                  SpyderCaseReceipt.validID(row.id) && ["report","delete"].contains(row.kind) &&
                  row.created > 0 && !row.match.isEmpty && (row.kind != "delete" || row.match == "delete") &&
                  (row.receipt?.accepts(row.id, kind: row.kind) ?? true)
              }) else { throw SpyderCaseError.invalidReceipt }
        return self
    }
}
