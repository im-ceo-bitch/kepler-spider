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

