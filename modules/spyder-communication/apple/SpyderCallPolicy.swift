import Foundation

/// Platform-neutral call configuration. Do not source credentials or policy from
/// remote SDP or the blockchain. Host loads independently operated TURN servers.
public enum SpyderCallPrivacy: Equatable { case standard, relayOnly }
public enum SpyderCallConfigurationError: Error { case invalidServer, missingTurn, unsafeLocalSDP, noConsent }
public struct SpyderIceServer {
    public let urls: [String]
    public let username: String
    public let credential: String
    public init(urls: [String], username: String = "", credential: String = "") {
        self.urls = urls; self.username = username; self.credential = credential
    }
}
public struct SpyderCallPolicy {
    public let privacy: SpyderCallPrivacy
    public let servers: [SpyderIceServer]
    public init(privacy: SpyderCallPrivacy, servers: [SpyderIceServer]) throws {
        guard servers.count <= 12 else { throw SpyderCallConfigurationError.invalidServer }
        var hasTurn = false
        for server in servers {
            guard !server.urls.isEmpty, server.urls.count <= 8 else { throw SpyderCallConfigurationError.invalidServer }
            for url in server.urls {
                let components = url.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard url.utf8.count <= 512, components.count == 2, !components[1].isEmpty,
                      !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
                      ["stun", "stuns", "turn", "turns"].contains(String(components[0])) else { throw SpyderCallConfigurationError.invalidServer }
                if components[0] == "turn" || components[0] == "turns" {
                    guard !server.username.isEmpty, !server.credential.isEmpty,
                          server.username.utf8.count <= 1024, server.credential.utf8.count <= 1024 else { throw SpyderCallConfigurationError.invalidServer }
                    hasTurn = true
                } else if privacy == .relayOnly { throw SpyderCallConfigurationError.invalidServer }
            }
        }
        if privacy == .relayOnly && !hasTurn { throw SpyderCallConfigurationError.missingTurn }
        self.privacy = privacy; self.servers = servers
    }
    /// Defense in depth, not a substitute for WebRTC relay-only ICE. Never
    /// rewrite SDP: reject and close if the library exposes unexpected candidates.
    public func validateLocalCandidate(_ candidate: String) throws {
        guard privacy == .relayOnly else { return }
        let fields = candidate.split(whereSeparator: { $0.isWhitespace })
        guard fields.count >= 8, fields[0].hasPrefix("candidate:"), fields[6] == "typ", fields[7] == "relay" else { throw SpyderCallConfigurationError.unsafeLocalSDP }
        if let i = fields.firstIndex(of: "raddr") {
            guard i + 1 < fields.count, ["0.0.0.0", "::"].contains(String(fields[i+1])) else { throw SpyderCallConfigurationError.unsafeLocalSDP }
        }
    }
    public func validateLocalSDP(_ sdp: String) throws {
        guard privacy == .relayOnly else { return }
        for raw in sdp.components(separatedBy: .newlines) {
            if raw.hasPrefix("a=candidate:") { try validateLocalCandidate(String(raw.dropFirst(2))) }
            // Use only placeholder address in SDP in maximum privacy mode.
            if raw.hasPrefix("c=") || raw.hasPrefix("o=") {
                let address = raw.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                guard ["0.0.0.0", "::", "127.0.0.1", "::1"].contains(address) else { throw SpyderCallConfigurationError.unsafeLocalSDP }
            }
            if raw.hasPrefix("a=rtcp:") && raw.contains(" IN ") {
                let address = raw.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                guard ["0.0.0.0", "::"].contains(address) else { throw SpyderCallConfigurationError.unsafeLocalSDP }
            }
        }
    }
}
