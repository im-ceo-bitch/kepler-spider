import Foundation

@main struct UniversalAuthBlock02Driver {
    static func main() throws {
        let state = String(repeating: "A", count: 43)
        let code = String(repeating: "B", count: 43)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let good = "spyder://identity-auth/callback?state=\(state)&code=\(code)"
        var checks = 0
        for method in SpyderBrowserAuthMethod.allCases {
            let url = try SpyderBrowserAuthPolicy.authorizeURL(method: method, state: state, challenge: code)
            let c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            precondition(c.scheme == "https" && c.host == "id.spyder.ac")
            precondition(c.path == "/api/v1/identity/browser/authorize")
            let items = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            precondition(items["method"] == method.rawValue && items["state"] == state)
            precondition(items["code_challenge_method"] == "S256" && items["code_challenge"] == code)
            precondition(items["redirect_uri"] == SpyderBrowserAuthPolicy.callback)
            precondition(items["code_verifier"] == nil && items["access_token"] == nil)
            checks += 1
        }
        let accepted = try SpyderBrowserAuthPolicy.code(from: URL(string: good)!, state: state, started: start, now: start.addingTimeInterval(299))
        precondition(accepted == code); checks += 1
        for bad in [
            good + "&state=" + state, good + "&code=" + code, good + "&extra=x",
            good + "#fragment", good.replacingOccurrences(of: "spyder://", with: "https://"),
            good.replacingOccurrences(of: "identity-auth", with: "identity-auth.example.com"),
            good.replacingOccurrences(of: "identity-auth", with: "user@identity-auth"),
            good.replacingOccurrences(of: "identity-auth", with: "identity-auth:90"),
            good.replacingOccurrences(of: "/callback", with: "/%63allback"),
            good.replacingOccurrences(of: state, with: code),
            good.replacingOccurrences(of: code, with: "bad"),
            "spyder://invite?state=\(state)&code=\(code)",
            "spyder://identity-auth/callback?state=\(state)"
        ] {
            do {
                _ = try SpyderBrowserAuthPolicy.code(from: URL(string: bad)!, state: state, started: start, now: start)
                fatalError("accepted malformed callback")
            } catch { checks += 1 }
        }
        for t in [-1.0, 300.0, 301.0] {
            do {
                _ = try SpyderBrowserAuthPolicy.code(from: URL(string: good)!, state: state, started: start, now: start.addingTimeInterval(t))
                fatalError("accepted invalid deadline")
            } catch SpyderBrowserAuthError.expired { checks += 1 }
        }
        precondition(!SpyderBrowserAuthPolicy.token("ab\r\ncd", min: 2))
        precondition(!SpyderBrowserAuthPolicy.token(String(repeating: "a", count: 4097), min: 32, max: 4096))
        checks += 2
        print("PASS: \(checks) browser authorization policy scenarios")
    }
}
