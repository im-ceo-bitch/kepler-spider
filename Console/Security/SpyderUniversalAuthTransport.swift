#if SPYDER_MESSENGER_V2
import Foundation
import SpyderCore

/// Deployment allowlist, baked into the signed app. No remote feature flag can
/// enable an unreviewed auth backend. Missing entries are always disabled.
enum SpyderUniversalAuthConfiguration {
    static var methods: Set<SpyderBrowserAuthMethod> {
        let raw = Bundle.main.object(forInfoDictionaryKey: "SpyderReviewedBrowserAuthMethods") as? [String] ?? []
        return Set(raw.compactMap(SpyderBrowserAuthMethod.init(rawValue:)))
    }
    static var nativeDeviceEnabled: Bool {
        // A local-only account cannot open network product sessions before
        // Genesis completes, even if this build has reviewed service flags.
        guard !SpiderGenesisPolicy.registrationPending() else { return false }
        return Bundle.main.object(forInfoDictionaryKey: "SpyderReviewedNativeDeviceAuth") as? Bool == true
    }
}

struct SpyderNativeServiceGrant: Decodable {
    let session: UniversalServiceSessionDescriptor
    let access_token: String
    let token_type: String
    func validateToken() throws {
        guard token_type == "Bearer", SpyderBrowserAuthPolicy.token(access_token, min: 32, max: 4096) else {
            throw SpyderBrowserAuthError.invalidResponse
        }
    }
}

struct SpyderBrowserExchange: Encodable {
    let version = 1
    let method: SpyderBrowserAuthMethod
    let client_id = "com.spyder.wallet"
    let redirect_uri = SpyderBrowserAuthPolicy.callback
    let code: String
    let code_verifier: String
    let state: String
}

struct SpyderBrowserServiceGrant: Decodable {
    enum Kind: String, Decodable { case draft, linked }
    let version: Int
    let audience: String
    let purpose: String
    let method: SpyderBrowserAuthMethod
    let state: String
    let kind: Kind
    let linked_account: UniversalIdentityReference?
    let issued_ms: UInt64
    let expires_ms: UInt64
    let scopes: [String]
    let access_token: String
    let token_type: String

    func validate(expected: SpyderBrowserExchange, now: UInt64) throws {
        guard version == 1, audience == SpyderBrowserAuthPolicy.origin, purpose == "native_service_signin",
              method == expected.method, state == expected.state, token_type == "Bearer",
              SpyderBrowserAuthPolicy.token(access_token, min: 32, max: 4096),
              (kind == .linked) == (linked_account != nil),
              issued_ms <= now, now < expires_ms, expires_ms - issued_ms <= 900_000,
              !scopes.isEmpty, Set(scopes).count == scopes.count,
              Set(scopes).isSubset(of: ["profile.read", "spaces.read"]) else { throw SpyderBrowserAuthError.invalidResponse }
    }
}

private final class SpyderNoAuthRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Small, fixed-origin, no-cookie client. All calls explicitly user-initiated.
/// Apple URLSession ATS/TLS validation remains enabled; no custom trust bypass.
final class SpyderUniversalAuthTransport {
    private let session: URLSession
    private let redirects = SpyderNoAuthRedirects()
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        session = URLSession(configuration: config)
    }
    deinit { session.invalidateAndCancel() }
    func cancel() { session.invalidateAndCancel() }

    func challenge(_ request: UniversalDeviceLoginRequest) async throws -> UniversalDeviceLoginChallenge {
        try await post("/api/v1/identity/device/challenge", body: request)
    }
    func exchange(_ proof: UniversalDeviceLoginProof) async throws -> SpyderNativeServiceGrant {
        try await post("/api/v1/identity/device/exchange", body: proof)
    }
    func signatureChallenge(_ request: UniversalDeviceLoginRequest) async throws -> UniversalDeviceLoginChallenge {
        try await post("/api/v1/identity/signatures/device/challenge", body: request)
    }
    func signatureExchange(_ proof: UniversalDeviceLoginProof) async throws -> SpyderNativeServiceGrant {
        try await post("/api/v1/identity/signatures/device/exchange", body: proof)
    }
    func browserExchange(_ code: SpyderBrowserExchange) async throws -> SpyderBrowserServiceGrant {
        try await post("/api/v1/identity/browser/exchange", body: code)
    }
    func logout(token: String) async throws {
        guard SpyderBrowserAuthPolicy.token(token, min: 32, max: 4096) else { throw SpyderBrowserAuthError.invalidResponse }
        _ = try await send("/api/v1/identity/session/logout", body: nil, token: token, status: 204)
    }
    private func post<Request: Encodable, Response: Decodable>(_ path: String, body: Request) async throws -> Response {
        let data = try await send(path, body: JSONEncoder().encode(body), token: nil, status: 200)
        return try JSONDecoder().decode(Response.self, from: data)
    }
    private func send(_ path: String, body: Data?, token: String?, status: Int) async throws -> Data {
        guard let url = URL(string: SpyderBrowserAuthPolicy.origin + path), (body?.count ?? 0) <= 16_384 else {
            throw SpyderBrowserAuthError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (bytes, rawResponse) = try await session.bytes(for: request, delegate: redirects)
        guard let response = rawResponse as? HTTPURLResponse, response.url == url else { throw SpyderBrowserAuthError.invalidResponse }
        if response.statusCode == 429 { throw SpyderBrowserAuthError.rateLimited }
        if response.statusCode == 401 || response.statusCode == 403 { throw SpyderBrowserAuthError.rejected }
        if response.statusCode == 503 { throw SpyderBrowserAuthError.unavailable }
        guard response.statusCode == status else { throw SpyderBrowserAuthError.invalidResponse }
        if status == 204 { return Data() }
        guard response.mimeType == "application/json",
              response.value(forHTTPHeaderField: "Cache-Control")?.lowercased().split(separator: ",")
                .contains(where: { $0.trimmingCharacters(in: .whitespaces) == "no-store" }) == true,
              response.expectedContentLength <= 32_768 else { throw SpyderBrowserAuthError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 32_768 else { throw SpyderBrowserAuthError.invalidResponse }
            data.append(byte)
        }
        return data
    }
}
#endif
