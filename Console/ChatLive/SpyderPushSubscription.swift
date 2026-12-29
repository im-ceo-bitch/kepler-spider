import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Origin and APNs environment come exclusively from the reviewed build resource.
/// Never send a device token to a URL chosen by a file, message, DNS hint or redirect.
struct SpyderPushConfiguration: Codable, Equatable, Sendable {
    let push_origin: String
    let push_environment: String
    var valid: Bool {
        guard ["production", "sandbox"].contains(push_environment),
              push_origin.hasPrefix("https://"), push_origin.utf8.count <= 261 else { return false }
        let host = push_origin.dropFirst(8)
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host != "workers.dev", !host.hasSuffix(".workers.dev"),
              let last = labels.last, last.utf8.contains(where: { (97...122).contains($0) }) else { return false }
        return labels.allSatisfy { part in
            (1...63).contains(part.utf8.count) && part.first != "-" && part.last != "-" &&
            part.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) || (97...122).contains($0) }
        }
    }
    static func bundled() -> Self? {
        guard let file = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json"),
              let data = try? Data(contentsOf: file), data.count <= 128 * 1024,
              let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        return value
    }
}

/// Prevent incidental interpolation, dump() and reflection of bearer grants
/// or Apple device tokens. Codable remains available for the actual wire format.
protocol SpyderPushPrivateValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}
extension SpyderPushPrivateValue {
    var description: String { "Private notification data" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
}

/// Each v1 object is flat. Foundation collapses duplicate keys when decoding
/// into a dictionary. Count members outside strings too, including escaped keys.
private func hasExactFields(_ data: Data, _ expected: Set<String>) -> Bool {
    guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(fields.keys) == expected else { return false }
    var quoted = false, escaped = false, members = 0
    for byte in data {
        guard byte != 0 else { return false } // Only UTF-8 payloads.
        if escaped { escaped = false }
        else if quoted && byte == 92 { escaped = true }
        else if byte == 34 { quoted.toggle() }
        else if !quoted && byte == 58 { members += 1 }
    }
    return members == expected.count
}

struct SpyderPushGrant: Codable, Equatable, Sendable, SpyderPushPrivateValue {
    let version: Int
    let owner: String
    let secret: String
    let environment: String
    let origin: String

    func matches(_ build: SpyderPushConfiguration) -> Bool {
        func key(_ value: String) -> Bool {
            value.utf8.count == 64 && value.contains(where: { $0 != "0" }) &&
            value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        return version == 1 && build.valid && environment == build.push_environment &&
            origin == build.push_origin && key(owner) && key(secret) && secret != owner
    }
    static func read(_ bytes: Data, owner: String, build: SpyderPushConfiguration) throws -> Self {
        guard bytes.count <= 2048, hasExactFields(bytes, ["version","owner","secret","environment","origin"]),
              let value = try? JSONDecoder().decode(Self.self, from: bytes),
              value.owner == owner, value.matches(build) else { throw SpyderPushFailure.invalid }
        return value
    }
}

enum SpyderPushFailure: Error, Equatable {
    case invalid, unavailable, storage, stale(Int64), unknown, denied, rejected
}

/// The cursor is persisted before every network attempt, including opt-out.
/// An interrupted unsubscribe must be retried even if no token is available.
struct SpyderPushRecord: Codable, Equatable, Sendable, SpyderPushPrivateValue {
    let grant: SpyderPushGrant
    var sequence: Int64 = 0
    var consent = false
    var mayBeActive = false
    mutating func reserve(enabled: Bool) throws -> Int64 {
        guard sequence >= 0, sequence < Int64.max else { throw SpyderPushFailure.invalid }
        sequence += 1
        if enabled { mayBeActive = true }
        return sequence
    }
}

struct SpyderPushRequest: Encodable, Sendable, SpyderPushPrivateValue {
    let version = 1
    let owner: String
    let environment: String
    let sequence: Int64
    let action: String
    let token: String?

    static func validToken(_ token: Data) -> Bool {
        (16...128).contains(token.count) && token.contains { $0 != 0 }
    }

    init(record: SpyderPushRecord, token: Data?) throws {
        guard record.sequence > 0, token.map(Self.validToken) ?? true else {
            throw SpyderPushFailure.invalid
        }
        owner = record.grant.owner
        environment = record.grant.environment
        sequence = record.sequence
        action = token == nil ? "unsubscribe" : "subscribe"
        self.token = token?.map { String(format: "%02x", $0) }.joined()
    }
}

struct SpyderPushReceipt: Codable, Equatable, Sendable {
    let version: Int
    let sequence: Int64
    let active: Bool
    let routes: Int
    let expires_ms: Int64
    static func checked(status: Int, body: Data, request: SpyderPushRequest, now: Int64) throws -> Self {
        guard body.count <= 4096 else { throw SpyderPushFailure.invalid }
        switch status {
        case 401: throw SpyderPushFailure.unknown
        case 403: throw SpyderPushFailure.denied
        case 422: throw SpyderPushFailure.rejected
        case 409:
            struct Conflict: Decodable { let version: Int; let sequence: Int64 }
            guard hasExactFields(body, ["version", "sequence"]),
                  let info = try? JSONDecoder().decode(Conflict.self, from: body), info.version == 1,
                  info.sequence >= request.sequence, info.sequence < Int64.max else { throw SpyderPushFailure.invalid }
            throw SpyderPushFailure.stale(info.sequence)
        case 200: break
        default: throw SpyderPushFailure.unavailable
        }
        guard hasExactFields(body, ["version", "sequence", "active", "routes", "expires_ms"]),
              let reply = try? JSONDecoder().decode(Self.self, from: body) else { throw SpyderPushFailure.invalid }
        try reply.validate(request: request, now: now)
        return reply
    }

    func validate(request: SpyderPushRequest, now: Int64) throws {
        guard version == 1, sequence == request.sequence, active == (request.action == "subscribe") else {
            throw SpyderPushFailure.invalid
        }
        // The dynamic subscription gateway allows at most 128 mailboxes per grant.
        if active {
            guard (1...128).contains(routes), now > 0, expires_ms > now,
                  expires_ms - now <= 7 * 86400_000 + 300_000 else { throw SpyderPushFailure.invalid }
        } else if routes != 0 || expires_ms != 0 { throw SpyderPushFailure.invalid }
    }
}

final class SpyderPushHTTP: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    static func makeRequest(_ message: SpyderPushRequest, grant: SpyderPushGrant,
                            build: SpyderPushConfiguration) throws -> URLRequest {
        guard grant.matches(build), message.owner == grant.owner, message.environment == grant.environment,
              let url = URL(string: build.push_origin + "/v1/subscriptions") else { throw SpyderPushFailure.invalid }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + grant.secret, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(message)
        return request
    }
    static func post(_ message: SpyderPushRequest, grant: SpyderPushGrant,
                     build: SpyderPushConfiguration) async throws -> SpyderPushReceipt {
        let request = try makeRequest(message, grant: grant, build: build)
        let options = URLSessionConfiguration.ephemeral
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.httpShouldSetCookies = false
        options.timeoutIntervalForResource = 18
        let session = URLSession(configuration: options, delegate: SpyderPushHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        #if canImport(FoundationNetworking)
        let (body, response) = try await session.data(for: request)
        #else
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= 4096 else { throw SpyderPushFailure.invalid }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 4096 else { throw SpyderPushFailure.invalid }
            body.append(byte)
        }
        #endif
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw SpyderPushFailure.invalid }
        return try SpyderPushReceipt.checked(status: http.statusCode, body: body, request: message,
                                             now: Int64(Date().timeIntervalSince1970 * 1000))
    }
}
