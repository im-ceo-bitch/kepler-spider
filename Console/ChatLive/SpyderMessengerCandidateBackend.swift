import Foundation

/// Application-side contract for the future native Rust provider. This is NOT
/// a network implementation. The provider must expose only verified identity
/// records, committed messages and authenticated receipts; no legacy server
/// token, wallet mnemonic, private payment key, or endpoint belongs here.
@MainActor protocol SpyderMessengerCandidateBackend: AnyObject {
    func profile() async throws -> SpyderChatPerson
    func contacts() async throws -> [SpyderChatPerson]
    func conversations() async throws -> [SpyderConversationSummary]
    func search(prefix: String) async throws -> [SpyderChatPerson]
    func connect(name: String, expectedIdentity: String?) async throws -> SpyderChatPerson
    func history(peer: String) async throws -> [SpyderServerMessage]
    /// Must return only after durable commit. clientID must be idempotent
    /// across retry; a queued message must remain queued in the UI.
    func send(peer: String, text: String, clientID: String) async throws
    func markRead(peer: String, ids: Set<String>) async throws
    func typing(peer: String, active: Bool) async throws
    func presence(active: Bool) async throws
    /// Each caller gets its own bounded subscription. Events contain no text.
    func changes() -> AsyncStream<Void>
    /// Must stop work and clear decrypted data, keys and event subscriptions.
    func lock()
}

@MainActor enum SpyderMessengerCandidateRegistry {
    // No default/stub backend: enabling the candidate without an actual
    // native provider fails closed. Production registration is a release gate.
    private(set) static var provider: (any SpyderMessengerCandidateBackend)?
    static func install(_ backend: any SpyderMessengerCandidateBackend) throws {
        guard SpyderMessengerCutoverPolicy.candidate, provider == nil else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        provider = backend
    }
    static func require() throws -> any SpyderMessengerCandidateBackend {
        guard SpyderMessengerCutoverPolicy.candidate, let provider else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        return provider
    }
    static func lock() { provider?.lock(); provider = nil }
}
