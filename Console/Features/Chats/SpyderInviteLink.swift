import Foundation

struct SpyderInviteEvent: Decodable, Identifiable {
    let peer_id: String
    let direction: String
    let source: String
    let at: String
    var id: String { peer_id + direction + at }
}

/// Only a contact capability is encoded. Never accepts a remote server URL or credentials.
enum SpyderInviteLink {
    static func code(from input: String) -> String? {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.range(of: "^[A-Fa-f0-9]{24}$", options: .regularExpression) != nil {
            return cleaned.uppercased()
        }
        guard let parts = URLComponents(string: cleaned), parts.scheme?.lowercased() == "spyder",
              parts.host?.lowercased() == "invite", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.path.isEmpty, parts.fragment == nil,
              let items = parts.queryItems, items.count == 1,
              items[0].name == "code", let code = items[0].value,
              code.range(of: "^[A-Fa-f0-9]{24}$", options: .regularExpression) != nil else { return nil }
        return code.uppercased()
    }

    static func url(code: String) -> URL? {
        guard let value = Self.code(from: code) else { return nil }
        var parts = URLComponents()
        parts.scheme = "spyder"
        parts.host = "invite"
        parts.queryItems = [URLQueryItem(name: "code", value: value)]
        return parts.url
    }
}


/// A public, non-authorizing hint. The native resolver must prove that the
/// current name owner equals identity before installing any peer/session.
struct SpyderIdentityInvite: Equatable, Sendable {
    let name: String
    let identity: String
    init?(name: String, identity: String) {
        guard let label = try? SpyderMessengerCutoverPolicy.name(name, prefix: false),
              identity.utf8.count == 64,
              identity.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.name = label + ".spyder"; self.identity = identity
    }
    var link: String { "spyder://contact/v1?name=\(name)&id=\(identity)" }
    var url: URL { URL(string: link)! } // only canonical ASCII name and hex identity
    static func parse(_ text: String) -> Self? {
        guard text.utf8.count <= 256 else { return nil }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: raw), parts.scheme == "spyder", parts.host == "contact",
              parts.path == "/v1", parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items[0].name == "name", items[1].name == "id", let name = items[0].value, let id = items[1].value,
              let invite = Self(name: name, identity: id), invite.link == raw else { return nil }
        return invite
    }
}

/// Kept only in process memory while onboarding/unlock completes. Never authorizes
/// a connection, never persists across a background transition or logout.
struct SpyderPendingIdentityInvite: Equatable, Sendable {
    let invite: SpyderIdentityInvite
    let expiresAt: Date
    init(invite: SpyderIdentityInvite, now: Date = Date()) {
        self.invite = invite; expiresAt = now.addingTimeInterval(600)
    }
    func valid(at now: Date = Date()) -> Bool { now < expiresAt && now >= expiresAt.addingTimeInterval(-600) }
}
