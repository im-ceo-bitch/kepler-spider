import Foundation

/// Wire policy shared with id.spyder.ac. Does not authorize a local identity.
enum SpyderBrowserAuthMethod: String, CaseIterable, Codable, Identifiable {
    case apple, google, email, passkey
    var id: String { rawValue }
}

enum SpyderBrowserAuthError: Error, Equatable {
    case unavailable, invalidResponse, expired, cancelled, rejected, rateLimited, offline
}

enum SpyderBrowserAuthPolicy {
    static let origin = "https://id.spyder.ac"
    static let callback = "spyder://identity-auth/callback"
    static let lifetime: TimeInterval = 300
    static func token(_ value: String, min: Int = 43, max: Int = 128) -> Bool {
        let bytes = value.utf8
        return bytes.count >= min && bytes.count <= max && bytes.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
    static func authorizeURL(method: SpyderBrowserAuthMethod, state: String, challenge: String) throws -> URL {
        guard token(state, min: 43, max: 43), token(challenge, min: 43, max: 43),
              var parts = URLComponents(string: origin + "/api/v1/identity/browser/authorize") else { throw SpyderBrowserAuthError.invalidResponse }
        parts.queryItems = [
            .init(name: "version", value: "1"), .init(name: "method", value: method.rawValue),
            .init(name: "client_id", value: "com.spyder.wallet"), .init(name: "redirect_uri", value: callback),
            .init(name: "state", value: state), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "purpose", value: "native_service_signin")
        ]
        guard let url = parts.url else { throw SpyderBrowserAuthError.invalidResponse }
        return url
    }
    /// Reject other schemes, hosts, fragments, userinfo, alternate paths,
    /// duplicate parameters and expired / unmatched attempts.
    static func code(from url: URL, state: String, started: Date, now: Date) throws -> String {
        guard now >= started, now.timeIntervalSince(started) < lifetime else { throw SpyderBrowserAuthError.expired }
        guard url.absoluteString.utf8.count <= 2048,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "spyder", c.host == "identity-auth", c.percentEncodedPath == "/callback",
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil,
              let items = c.queryItems, items.count == 2,
              items.filter({ $0.name == "state" }).count == 1,
              items.filter({ $0.name == "code" }).count == 1,
              token(state, min: 43, max: 43),
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value, token(code) else {
            throw SpyderBrowserAuthError.invalidResponse
        }
        return code
    }
}
