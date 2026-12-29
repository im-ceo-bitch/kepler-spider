import Foundation
import Security
import SwiftUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers

// Spyder Chat Devnet identity is separate from the BIP-39 wallet. Never upload recovery words.
// Chat v2 stores only encrypted envelopes. Legacy v1 server may have historic plaintext;
// do not fetch historic plaintext through v2 and do not silently fall back to insecure delivery.
private struct SpyderChatIdentity: Codable {
    var id: String
    var secret: String
    var inviteCode: String
    var name: String
    var username: String?
    var server: String?  // Optional to decode older Keychain identities.
    var kind: String? = nil   // nil for legacy main identity
    var bio: String? = nil
    var status: String? = nil
    var avatar: SpyderPersonaAvatar? = nil
    var privacyMode: SpyderPersonaPrivacy? = nil
    var token: String { "\(id).\(secret)" }
}

struct SpyderPersonaAvatar: Codable, Hashable {
    let version: Int
    let style: String
    let accent: String
    let seed: String

    var motion: SpyderAvatarMotion { SpyderAvatarMotion(rawValue: style) ?? .web }
    var color: SpyderSignalAccent { SpyderSignalAccent(rawValue: accent) ?? .blue }
}

struct SpyderChatPerson: Identifiable, Codable, Hashable {
    var privacy_mode: SpyderPersonaPrivacy? = nil
    let id: String
    let name: String
    let username: String?
    var bio: String? = nil
    var status: String? = nil
    var avatar: SpyderPersonaAvatar? = nil
}

/// Public attachment metadata only. Keys and capabilities never leave the Rust journal.
struct SpyderNativeAttachmentInfo: Codable, Hashable {
    let kind: String
    let filename: String
    let mime: String
    let bytes: Int
    static let maxBytes = 8 * 1024 * 1024
    static func validSelection(_ sizes: [Int], perFile: Int, maxCount: Int, maxTotal: Int) -> Bool {
        guard perFile > 0, maxCount > 0, maxTotal > 0, !sizes.isEmpty, sizes.count <= maxCount else { return false }
        var remaining = maxTotal
        for size in sizes {
            guard size > 0, size <= perFile, size <= remaining else { return false }
            remaining -= size
        }
        return true
    }
    var valid: Bool {
        ["photo", "video", "voice", "document"].contains(kind) && (1...Self.maxBytes).contains(bytes) &&
        !filename.isEmpty && filename.utf8.count <= 255 && filename != "." && filename != ".." &&
        !filename.contains("/") && !filename.contains("\\") && !filename.contains(":") &&
        !filename.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.value == 0x202e } &&
        !mime.isEmpty && mime.utf8.count <= 127 && mime.contains("/") &&
        mime.utf8.allSatisfy { (33...126).contains($0) }
    }
}

struct SpyderServerMessage: Codable, Identifiable, Hashable {
    let id: String
    let client_id: String
    let sender_id: String
    let recipient_id: String
    let text: String
    let created_at: String
    var delivered_at: String? = nil
    var read_at: String? = nil
    var verified = true
    var queued: Bool? = nil // new backend: durable local commit, not sent
    var replyTo: String? = nil
    var editRevision: UInt64? = nil
    var localReaction: String? = nil
    var remoteReaction: String? = nil
    var localReactionRevision: UInt64? = nil
    var hasAttachment: Bool? = nil
    var nativeAttachment: SpyderNativeAttachmentInfo? = nil
}

struct SpyderContactPreferences: Decodable, Equatable {
    let muted: Bool
    let hidden: Bool
    var pinned: Bool? = nil
    var archived: Bool? = nil
    var removed: Bool? = nil
    var clear_through: Int? = nil
}

private struct SpyderChatList: Decodable {
    let preferences: [String: SpyderContactPreferences]?
    let contacts: [SpyderChatPerson]
    let requests: [SpyderChatPerson]
    let invite_code: String
}
private struct SpyderChatSearchResult: Decodable { let users: [SpyderChatPerson] }
private struct SpyderChatHistory: Decodable { let messages: [SpyderEncryptedMessage] }
private struct SpyderChatPeerKeyResponse: Decodable { let keys: SpyderPeerKeys }
private struct SpyderChatKeysAck: Decodable { let status: String }
private struct SpyderChatErrorResponse: Decodable { let error: String }

private enum SpyderChatKeychain {
    static let service = "com.spyder.wallet.spyder.chat.devnet.v1"
    static let account = "device-identity"
    static let indexAccount = "persona-index"
    static let activeKey = "spyder.chat.active.persona.v1"

    static func load(account requested: String = account) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: requested,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var object: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &object) == errSecSuccess else { return nil }
        return object as? Data
    }

    static func save(_ data: Data, account requested: String = account) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: requested
        ]
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: requested,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let existing = SecItemCopyMatching(query as CFDictionary, nil)
        let code: OSStatus
        if existing == errSecSuccess {
            code = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            code = SecItemAdd(attrs as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw NSError(domain: "SpyderChatKeychain", code: Int(code)) }
    }
}

private enum SpyderChatNetworkError: LocalizedError {
    case invalidServer, missingAccount, rejected(Int, String), invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidServer: "Укажи HTTPS-адрес своего сервера Spyder Chat."
        case .missingAccount: "Создай профиль чата на этом устройстве."
        case .rejected(let status, let code):
            switch code {
            case "unknown_contacts_limited": "Пользователь ограничил неизвестных. Попроси его QR или ссылку приглашения."
            case "username_required": "Сначала задай @username в личных данных, затем включи Public."
            case "recipient_hidden": "Пользователь закрыл новые подключения."
            case "blocked": "Подключение к этому контакту недоступно."
            case "recipient_private", "invalid_recipient": "Контакт не найден или недоступен по @username. Используй его код приглашения."
            case "rate_limited": "Слишком много попыток. Попробуй позже."
            default: "Сервер чата: \(code) (HTTP \(status))."
            }
        case .invalidResponse: "Сервер ответил в неизвестном формате."
        }
    }
}

/// Newer reads of one window win even when an earlier result arrives later.
/// A different conversation never invalidates the currently displayed one.
struct SpyderNativeLoadOrder {
    enum Scope: Hashable { case inbox, history(String), draft(String) }
    private var issued: [Scope: UUID] = [:]
    mutating func begin(_ scope: Scope) -> UUID {
        let ticket = UUID()
        issued[scope] = ticket
        return ticket
    }
    func owns(_ ticket: UUID, _ scope: Scope) -> Bool { issued[scope] == ticket }
}

/// Suppress duplicates only while in flight or until the journal reflects
/// the local read. Never share receipt state between peers or lock epochs.
struct SpyderNativeReadLedger {
    private var pending: [String: Set<String>] = [:]
    private var confirmed: [String: Set<String>] = [:]
    mutating func begin(peer: String, ids: Set<String>) -> Set<String> {
        let fresh = ids.subtracting(pending[peer] ?? []).subtracting(confirmed[peer] ?? [])
        if !fresh.isEmpty { pending[peer, default: []].formUnion(fresh) }
        return fresh
    }
    mutating func finish(peer: String, requested: Set<String>, committed: Set<String>) {
        pending[peer]?.subtract(requested)
        confirmed[peer, default: []].formUnion(requested.intersection(committed))
    }
    mutating func reconcile(peer: String, history: [SpyderServerMessage]) {
        guard confirmed[peer]?.isEmpty == false else { return }
        let unread = history.lazy.filter { $0.sender_id == peer && $0.read_at == nil }.map(\.id)
        confirmed[peer]?.formIntersection(unread)
    }
}

@MainActor
final class SpyderChatStore: ObservableObject {
    @Published private(set) var personaPrivacy: SpyderPersonaPrivacy = .private
    @Published private(set) var personaStyle = SpyderPersonaStylePreferences()
    @Published private(set) var conversations: [SpyderConversationSummary] = []
    @Published private(set) var conversationPreviews: [String: String] = [:]
    private var encryptedCache: [String: [String: SpyderEncryptedMessage]] = [:]
    private var cacheEpoch = 0
    private var candidateRefreshToken: UUID?
    private var refreshRequested = false
    @Published private(set) var pathUnavailable = false
    @Published private(set) var pathCheck = UUID()
    @Published private(set) var recoveryFailed = false
    private var recovery = SpyderRecoveryWorker()
    private var pushRecovery = SpyderRecoveryWorker()
    private var mailboxRecovery = SpyderRecoveryWorker()
    private var foregroundPush: SpyderIdentitySessionTicket?
    private var pushCadence = SpyderPushCadence()
    private let pushTimer = SpyderPushTimer()
    @Published private(set) var subscriptionState: SpyderPushState = .unconfigured
    private lazy var delivery: SpyderPushDelivery = {
        let client = SpyderPushDelivery(build: .bundled(), storage: SpyderPushKeychain())
        client.changed = { [weak self] state in self?.subscriptionState = state }
        return client
    }()
    @Published private(set) var contactRecovery: SpyderNativeWalletBackend.Restoration = .complete
    @Published private(set) var messageRequests: [SpyderMessageRequest] = []
    @Published private(set) var requestRefreshFailed = false
    @Published private(set) var inboxReadFailed = false
    private var requestGeneration = UUID()
    private var requestsInFlight: Set<String> = []
    private var nativeWindows: [String: SpyderNativeWalletBackend.Window] = [:]
    private var nativeLoads = SpyderNativeLoadOrder()
    private var nativeReads = SpyderNativeReadLedger()
    @Published private(set) var nativeChatState: [String: SpyderNativeWalletBackend.LocalState] = [:]
    private var nativeStateBusy: Set<String> = []
    private var nativeActionBusy: Set<String> = []
    @Published private(set) var nativeMoreHistory: Set<String> = []
    @Published private(set) var candidateStartupAttempt = UUID()
    @Published private(set) var candidateStarting = false
    private var candidateLease = SpyderMessengerRuntimeLease()
    private var candidateAuthorization: (@MainActor () -> Bool)?
    var candidateReady: Bool {
        usesCandidateEvents && decryptionAllowed && hasIdentity && encryptionReady && connected && hasConfiguredServer && candidateLease.ownsIdentity(activePersonaID) && candidateAuthorization?() == true
    }
    var candidateMessageEpoch: Int? { candidateReady ? cacheEpoch : nil }
    func isCandidateReady(for ticket: SpyderIdentitySessionTicket?) -> Bool {
        candidateReady && candidateLease.owns(ticket)
    }
    /// Idempotent: SwiftUI's change handler and startup task can run in either order.
    func synchronizeCandidateSession(_ ticket: SpyderIdentitySessionTicket?) {
        let previous = candidateLease.ticket
        guard usesCandidateEvents, candidateLease.synchronize(ticket) else { return }
        // An unbound cold tap can wait for the first authentication only.
        if previous != nil { SpyderInboxWake.pending.clear() }
        pausePushMaintenance()
        pushCadence.reset()
        mailboxRecovery.cancel()
        mailboxRecovery = SpyderRecoveryWorker()
        if pathUnavailable { pathUnavailable = false }
        candidateAuthorization = nil
        pushPermissionGeneration = UUID()
        lastPushToken = nil
        candidateAPNsTokenReady = false
        pushStatus = nil
        delivery.lock()
        subscriptionState = delivery.state
        SpyderMessengerCandidateRegistry.lock()
        clearDecryptedCache()
    }
    /// Genesis may release only its own session, never a replacement started
    /// by the normal root or another wallet epoch.
    func endCandidateSession(ticket: SpyderIdentitySessionTicket) {
        guard candidateLease.ticket == ticket else { return }
        synchronizeCandidateSession(nil)
    }
    func ownsCandidateStartup(_ ticket: SpyderIdentitySessionTicket, attempt: UUID) -> Bool {
        candidateLease.permits(ticket, attempt: attempt) && candidateAuthorization?() == true
    }
    func clearCandidateSearch() {
        guard usesCandidateEvents else { return }
        searchGeneration = UUID(); searchResults = []; searching = false
    }
    func requestCandidateRestart() {
        guard usesCandidateEvents, !candidateStarting, !candidateReady else { return }
        candidateStartupAttempt = UUID()
    }
    func beginCandidateStartup(ticket: SpyderIdentitySessionTicket, authorized: @escaping @MainActor () -> Bool) -> UUID? {
        guard authorized() else { return nil }
        synchronizeCandidateSession(ticket)
        guard usesCandidateEvents, !isCandidateReady(for: ticket),
              let attempt = candidateLease.begin(ticket) else { return nil }
        candidateAuthorization = authorized
        // A retry never adopts a provider or pending registration from an older run.
        SpyderMessengerCandidateRegistry.lock()
        clearDecryptedCache(); candidateStarting = true; serverStatus = nil; errorMessage = nil
        return attempt
    }
    func resumeCandidateStartup(ticket: SpyderIdentitySessionTicket, attempt: UUID) -> Bool {
        guard ownsCandidateStartup(ticket, attempt: attempt), !Task.isCancelled,
              SpyderMessengerCandidateRegistry.provider != nil else { return false }
        (SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend)?.updateNetworkPath(offline: pathUnavailable)
        decryptionAllowed = true
        return true
    }
    func finishCandidateStartup(ticket: SpyderIdentitySessionTicket, attempt: UUID, failed: Bool) {
        guard ownsCandidateStartup(ticket, attempt: attempt), !Task.isCancelled else { return }
        if failed {
            SpyderMessengerCandidateRegistry.lock()
            clearDecryptedCache()
            serverStatus = "Не удалось запустить новый движок. Проверьте сетевую регистрацию Spyder ID и подключение."
        }
        candidateStarting = false
    }
    private var decryptionAllowed = false
    private var previewMessageIDs: [String: SpyderEncryptedMessage] = [:]
    private var acknowledgedRead: Set<String> = []
    private var pendingRead: Set<String> = []
    private let persistsSelection: Bool
    let conversationOwnerID: String?
    @Published private(set) var contactPreferences: [String: SpyderContactPreferences] = [:]
    @Published private(set) var lastConnectedPerson: SpyderChatPerson?
    @Published var pendingInviteCode: String?
    @Published private(set) var limitUnknownContacts = false
    @Published private(set) var inviteHistory: [SpyderInviteEvent] = []

    @Published private(set) var personaIDs: [String] = []
    @Published private(set) var activePersonaID: String?
    @Published private(set) var myBio = ""
    @Published private(set) var myStatus = ""
    @Published private(set) var myAvatar: SpyderPersonaAvatar?
    @Published private(set) var personaKind = "public"
    @Published private(set) var hasIdentity = false
    @Published private(set) var myName = ""
    @Published private(set) var myUsername = ""
    @Published private(set) var searchResults: [SpyderChatPerson] = []
    @Published private(set) var searching = false
    private var searchGeneration = UUID()
    @Published private(set) var inviteCode = ""
    @Published private(set) var contacts: [SpyderChatPerson] = []
    @Published private(set) var requests: [SpyderChatPerson] = []
    @Published private(set) var messageByPeer: [String: [SpyderServerMessage]] = [:]
    @Published var serverAddress: String = ""
    @Published var errorMessage: String?
    @Published private(set) var working = false
    @Published private(set) var connected = false
    @Published private(set) var refreshing = false
    @Published private(set) var checkingServer = false
    @Published private(set) var peerFingerprints: [String: String] = [:]
    @Published private(set) var encryptionReady = false
    @Published private(set) var discoverable = false
    @Published private(set) var serverStatus: String?
    @Published private(set) var pushEnabled = UserDefaults.standard.bool(forKey: SpyderMessengerCutoverPolicy.candidate ? "spyder.messenger.push.optin.v2" : "spyder.chat.push.optin")
    @Published private(set) var candidateAPNsTokenReady = false
    private var pushPermissionGeneration = UUID()
    @Published private(set) var pushStatus: String?
    @Published private(set) var pushProviderReady: Bool? = nil
    @Published private(set) var pushRegisteredOnServer: Bool? = nil
    @Published private(set) var pushSoundOnServer: String? = nil
    @Published private(set) var lastAPNsResponse: Int? = nil
    @Published private(set) var lastAPNsAttempt: String? = nil
    private static let pendingUnregisterKey = "spyder.chat.push.unregister.pending"
    private static let soundKey = "spyder.chat.sound.preference"
    // Retain the APNs token only in memory. Retry once service connectivity returns.
    private var lastPushToken: Data?
    private var lastRegisteredPushToken: Data?

    var hasConfiguredServer: Bool {
        if SpyderMessengerCutoverPolicy.candidate { return SpyderMessengerCandidateRegistry.provider != nil }
        guard let url = URL(string: serverAddress), url.scheme == "https", url.host != nil else { return false }
        return true
    }

    private var identity: SpyderChatIdentity?
    private static let serverKey = "spyder.chat.server.url.v1"
    private func identityAccount(for id: String) -> String {
        // Old primary profile remains at the original Keychain address.
        id == primaryID ? SpyderChatKeychain.account : "persona:" + id
    }
    private var primaryID: String? { personaIDs.first }
    private func loadProfile(_ record: SpyderChatIdentity) {
        identity = record
        activePersonaID = record.id
        hasIdentity = true
        myName = record.name
        myUsername = record.username ?? ""
        myBio = record.bio ?? ""
        myStatus = record.status ?? ""
        myAvatar = record.avatar
        personaPrivacy = record.privacyMode ?? .private
        personaStyle = SpyderPersonaStyleStore.load(persona: record.id,
            server: record.server ?? SpyderChatEndpoint.production)
        personaKind = record.kind ?? "public"
        inviteCode = record.inviteCode
        encryptionReady = false
        connected = false
    }
    private func saveIdentity(_ record: SpyderChatIdentity) throws {
        try SpyderChatKeychain.save(JSONEncoder().encode(record), account: identityAccount(for: record.id))
    }
    private func persistPersonaIndex() throws {
        try SpyderChatKeychain.save(JSONEncoder().encode(personaIDs), account: SpyderChatKeychain.indexAccount)
    }
    private func resetPersonaCaches() {
        cacheEpoch += 1
        encryptedCache = [:]
        conversations = []; conversationPreviews = [:]; previewMessageIDs = [:]
        acknowledgedRead = []; pendingRead = []
        lastConnectedPerson = nil
        contactPreferences = [:]
        limitUnknownContacts = false
        inviteHistory = []
        contacts = []; requests = []; searchResults = []
        messageByPeer = [:]; peerFingerprints = [:]
        lastRegisteredPushToken = nil
        pushRegisteredOnServer = nil
        errorMessage = nil
    }

    init(personaID: String? = nil, persistsSelection: Bool = true, conversationOwnerID: String? = nil) {
        self.decryptionAllowed = !persistsSelection
        self.persistsSelection = persistsSelection
        self.conversationOwnerID = conversationOwnerID
        if SpyderMessengerCutoverPolicy.candidate { return } // never read legacy account or bind its keys
        let bundled = Bundle.main.object(forInfoDictionaryKey: "SpyderChatServerURL") as? String
        let saved = UserDefaults.standard.string(forKey: Self.serverKey)
        if let data = SpyderChatKeychain.load(),
           let original = try? JSONDecoder().decode(SpyderChatIdentity.self, from: data) {
            if let saved = SpyderChatKeychain.load(account: SpyderChatKeychain.indexAccount),
               let list = try? JSONDecoder().decode([String].self, from: saved), list.first == original.id {
                personaIDs = Array(list.prefix(8))
            } else {
                personaIDs = [original.id]
                try? persistPersonaIndex()
            }
            // Legacy E2EE keys always belong to the original identity.
            SpyderChatAppearanceStore.migrateLegacy(to: original.id)
            try? SpyderMessageCrypto.bindLegacyPersona(original.id)
            let desired = personaID ?? UserDefaults.standard.string(forKey: SpyderChatKeychain.activeKey) ?? original.id
            let loaded = desired == original.id ? original : personaIDs.dropFirst().compactMap { id -> SpyderChatIdentity? in
                guard id == desired, let stored = SpyderChatKeychain.load(account: "persona:" + id) else { return nil }
                return try? JSONDecoder().decode(SpyderChatIdentity.self, from: stored)
            }.first
            loadProfile(loaded ?? original)
        }
        // The old TestFlight build could omit the build-time URL; use the deployed
        // public endpoint without asking users to enter infrastructure addresses.
        serverAddress = SpyderChatEndpoint.resolve(identity: identity?.server,
                                                   bundled: bundled, saved: saved)
    }

    func configureServer() throws {
        try SpyderMessengerCutoverPolicy.requireLegacy()
        guard let normalized = SpyderChatEndpoint.normalized(serverAddress) else {
            throw SpyderChatNetworkError.invalidServer
        }
        serverAddress = normalized
        UserDefaults.standard.set(normalized, forKey: Self.serverKey)
    }

    private func randomHex(_ byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let count = bytes.count
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw SpyderChatNetworkError.invalidResponse
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func endpoint(_ path: String) throws -> URL {
        try SpyderMessengerCutoverPolicy.requireLegacy()
        guard let base = URL(string: serverAddress), base.scheme == "https" else {
            throw SpyderChatNetworkError.invalidServer
        }
        // URL(relativeTo:) preserves the query string in /v1/messages?peer=...
        guard path.hasPrefix("/"), let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw SpyderChatNetworkError.invalidServer
        }
        return url
    }

    private func perform<T: Decodable>(_ path: String, method: String = "GET", payload: Data? = nil, anonymous: Bool = false) async throws -> T {
        guard !usesCandidateEvents else { throw SpyderMessengerCutoverPolicy.Failure.unsupported }
        var request = URLRequest(url: try endpoint(path))
        request.httpMethod = method
        request.timeoutInterval = 18
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let payload {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
        }
        if !anonymous {
            guard let identity else { throw SpyderChatNetworkError.missingAccount }
            if let bound = identity.server,
               SpyderChatEndpoint.normalized(bound) != SpyderChatEndpoint.normalized(serverAddress) {
                throw SpyderChatNetworkError.invalidServer
            }
            request.setValue("Bearer \(identity.token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpyderChatNetworkError.invalidResponse }
        guard 200..<300 ~= http.statusCode else {
            let code = (try? JSONDecoder().decode(SpyderChatErrorResponse.self, from: data).error) ?? "request_failed"
            throw SpyderChatNetworkError.rejected(http.statusCode, code)
        }
        guard let decoded = try? JSONDecoder().decode(T.self, from: data) else { throw SpyderChatNetworkError.invalidResponse }
        return decoded
    }

    private func verifyExpectedServer() async throws {
        struct Health: Decodable {
            let status: String
            let service: String
            let version: Int
            let e2ee: Bool
        }
        // The existing /health route belongs to MessageChain; chat has its own health path.
        let health: Health = try await perform("/chat/health", anonymous: true)
        guard health.status == "ok", health.service == "spyder-chat-devnet", health.version == 2, health.e2ee else {
            throw SpyderChatNetworkError.invalidResponse
        }
    }

    /// Check the deployed Spyder Chat devnet endpoint before registration.
    /// A valid response must identify the expected service and protocol version.
    func probeServer() async {
        guard !checkingServer else { return }
        checkingServer = true
        defer { checkingServer = false }
        do {
            try configureServer()
            try await verifyExpectedServer()
            serverStatus = "Сервер Spyder Chat доступен"
        } catch {
            guard !Task.isCancelled else { return }
            serverStatus = "Не удалось подключиться к серверу: " + error.localizedDescription
        }
    }

    func register(name: String, username: String, discoverable: Bool = false) async {
        if SpyderMessengerCutoverPolicy.candidate { errorMessage = SpyderMessengerCutoverPolicy.Failure.unsupported.localizedDescription; return }
        guard !working, identity == nil else { return }
        working = true
        defer { working = false }
        do {
            try configureServer()
            try await verifyExpectedServer()
            let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36))
            guard !cleaned.isEmpty else { errorMessage = "Введите имя для чата."; return }
            let handle = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "@", with: "")
            guard handle.range(of: "^[a-z][a-z0-9_]{2,19}$", options: .regularExpression) != nil else {
                errorMessage = "Username: 3–20 символов, латинские буквы, цифры и _. Начни с буквы."
                return
            }
            // Local device-specific chat keys are unrelated to the wallet recovery phrase.
            let candidate = SpyderChatIdentity(id: try randomHex(16), secret: try randomHex(32), inviteCode: try randomHex(12).uppercased(), name: cleaned, username: handle, server: serverAddress)
            struct Register: Encodable { let id: String; let secret: String; let invite_code: String; let name: String; let username: String; let keys: SpyderPeerKeys; let discoverable: Bool }
            struct Ack: Decodable { let id: String; let name: String; let username: String?; let invite_code: String }
            try SpyderMessageCrypto.bindLegacyPersona(candidate.id)
            let publicKeys = try SpyderMessageCrypto.localKeys(personaID: candidate.id)
            let body = try JSONEncoder().encode(Register(id: candidate.id, secret: candidate.secret, invite_code: candidate.inviteCode, name: candidate.name, username: handle, keys: publicKeys, discoverable: discoverable))
            let response: Ack = try await perform("/v1/register", method: "POST", payload: body, anonymous: true)
            guard response.id == candidate.id, response.invite_code == candidate.inviteCode else { throw SpyderChatNetworkError.invalidResponse }
            try SpyderChatKeychain.save(JSONEncoder().encode(candidate))
            personaIDs = [candidate.id]
            try persistPersonaIndex()
            try SpyderMessageCrypto.bindLegacyPersona(candidate.id)
            loadProfile(candidate)
            hasIdentity = true
            myName = candidate.name
            myUsername = handle
            inviteCode = candidate.inviteCode
            connected = true
            encryptionReady = true
            await refresh()
        } catch { errorMessage = error.localizedDescription }
    }

    /// Registers a truly separate server account and E2EE keypair, not an alias.
    /// Secondary accounts are invite-only and do not register APNs tokens.
    func createPrivatePersona(name: String) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate { errorMessage = SpyderMessengerCutoverPolicy.Failure.unsupported.localizedDescription; return false }
        guard hasIdentity, !working, personaIDs.count < 8 else { return false }
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36))
        guard !cleaned.isEmpty else { errorMessage = "Укажи имя приватной личности"; return false }
        working = true
        defer { working = false }
        do {
            try configureServer()
            try await verifyExpectedServer()
            let id = try randomHex(16)
            let keys = try SpyderMessageCrypto.localKeys(personaID: id)
            let candidate = SpyderChatIdentity(id: id, secret: try randomHex(32),
                inviteCode: try randomHex(12).uppercased(), name: cleaned,
                username: nil, server: serverAddress, kind: "private")
            struct Registration: Encodable {
                let id: String; let secret: String; let invite_code: String
                let name: String; let keys: SpyderPeerKeys; let discoverable: Bool
            }
            struct Ack: Decodable { let id: String; let invite_code: String }
            let body = try JSONEncoder().encode(Registration(id: id, secret: candidate.secret,
                invite_code: candidate.inviteCode, name: cleaned, keys: keys, discoverable: false))
            let ack: Ack = try await perform("/v1/register", method: "POST", payload: body, anonymous: true)
            guard ack.id == id, ack.invite_code == candidate.inviteCode else { throw SpyderChatNetworkError.invalidResponse }
            // Save credentials first. If index fails, do not claim the persona is usable.
            try SpyderChatKeychain.save(JSONEncoder().encode(candidate), account: "persona:" + id)
            personaIDs.append(id)
            do { try persistPersonaIndex() }
            catch { personaIDs.removeLast(); throw error }
            await activatePersona(id)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func activatePersona(_ id: String) async {
        if SpyderMessengerCutoverPolicy.candidate { errorMessage = SpyderMessengerCutoverPolicy.Failure.unsupported.localizedDescription; return }
        guard personaIDs.contains(id), id != identity?.id else { return }
        guard let data = SpyderChatKeychain.load(account: identityAccount(for: id)),
              let next = try? JSONDecoder().decode(SpyderChatIdentity.self, from: data) else {
            errorMessage = "Ключи этой личности недоступны на устройстве"
            return
        }
        resetPersonaCaches()
        loadProfile(next)
        if persistsSelection { UserDefaults.standard.set(id, forKey: SpyderChatKeychain.activeKey) }
        // Never share the same APNs device token with a private persona.
        if next.kind == "private" { pushStatus = "Приватная личность: push отключён для снижения связи между профилями" }
        await refresh()
    }

    func personaSummary(_ id: String) -> (name: String, username: String, kind: String, bio: String, status: String, avatar: SpyderPersonaAvatar?, privacy: SpyderPersonaPrivacy, style: SpyderPersonaStylePreferences)? {
        guard let data = SpyderChatKeychain.load(account: identityAccount(for: id)),
              let item = try? JSONDecoder().decode(SpyderChatIdentity.self, from: data) else { return nil }
        return (item.name, item.username ?? "", item.kind ?? "public", item.bio ?? "", item.status ?? "", item.avatar,
            item.privacyMode ?? .private, SpyderPersonaStyleStore.load(persona: id, server: item.server ?? serverAddress))
    }

    /// Profile fields are visible to accepted contacts. Server-side profile data
    /// is not cryptographically signed; key trust is still verified separately.
    func updateProfile(bio: String, status: String, motion: SpyderAvatarMotion, accent: SpyderSignalAccent) async -> Bool {
        guard let current = identity else { return false }
        guard bio.count <= 160, status.count <= 64 else {
            errorMessage = "Биография — до 160, статус — до 64 символов"
            return false
        }
        do {
            let seed: String
            if let existing = current.avatar?.seed { seed = existing }
            else { seed = try randomHex(16) }
            let avatar = SpyderPersonaAvatar(version: 1, style: motion.rawValue, accent: accent.rawValue, seed: seed)
            struct Payload: Encodable { let bio: String; let status: String; let avatar: SpyderPersonaAvatar }
            let response: SpyderChatPerson = try await perform("/v3/profile", method: "POST",
                payload: JSONEncoder().encode(Payload(bio: bio, status: status, avatar: avatar)))
            guard response.id == current.id, var saved = identity, saved.id == current.id else { return false }
            saved.bio = bio; saved.status = status; saved.avatar = avatar
            try saveIdentity(saved)
            identity = saved
            myBio = bio; myStatus = status; myAvatar = avatar
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// APNs token is never cached on disk. The app delegate gives us a fresh token.
    func registerPushToken(_ data: Data) async {
        if usesCandidateEvents {
            guard pushEnabled, SpyderPushRequest.validToken(data),
                  let owner = candidateLease.ticket?.identityID,
                  (try? delivery.consented(owner: owner)) == true else { return }
            pushCadence.reset()
            lastPushToken = data
            candidateAPNsTokenReady = true
            pushStatus = nil
            await syncDelivery()
            return
        }
        guard pushEnabled, hasIdentity, hasConfiguredServer, personaKind != "private" else { return }
        if lastPushToken != data { lastRegisteredPushToken = nil }
        lastPushToken = data
        guard lastRegisteredPushToken != data else { return }
        let token = data.map { String(format: "%02x", $0) }.joined()
        guard token.count >= 32, token.count <= 256, token.count.isMultiple(of: 2) else {
            pushStatus = "APNs вернул неверный токен"
            return
        }
        do {
            struct Payload: Encodable { let token: String; let sound: String }
            let preferred = UserDefaults.standard.string(forKey: Self.soundKey) ?? "pulse"
            let ack: SpyderChatKeysAck = try await perform("/v2/push/register", method: "POST",
                payload: JSONEncoder().encode(Payload(token: token, sound: preferred)))
            guard ack.status == "registered" else { throw SpyderChatNetworkError.invalidResponse }
            lastRegisteredPushToken = data
            pushStatus = "APNs-токен зарегистрирован на сервере"
            await refreshPushDiagnostics()
        } catch {
            pushStatus = "Уведомления недоступны: " + error.localizedDescription
        }
    }

    func refreshPushDiagnostics() async {
        if usesCandidateEvents {
            // Token availability and a gateway subscription are independent.
            await syncDelivery()
            pushProviderReady = nil; pushRegisteredOnServer = nil; pushSoundOnServer = nil
            lastAPNsResponse = nil; lastAPNsAttempt = nil
            return
        }
        guard hasIdentity && hasConfiguredServer else {
            pushProviderReady = nil
            pushRegisteredOnServer = nil
            return
        }
        struct Status: Decodable {
            let provider_ready: Bool
            let enabled: Bool
            let sound: String?
            let last_apns_status: Int?
            let last_attempt_at: String?
        }
        do {
            let response: Status = try await perform("/v2/push/status")
            pushProviderReady = response.provider_ready
            pushRegisteredOnServer = response.enabled
            pushSoundOnServer = response.sound
            lastAPNsResponse = response.last_apns_status
            lastAPNsAttempt = response.last_attempt_at
        } catch {
            pushProviderReady = nil
            pushRegisteredOnServer = nil
            pushStatus = "Не удалось проверить подписку: " + error.localizedDescription
        }
    }

    func updatePushSound(_ sound: String) async {
        guard ["pulse", "system", "mute"].contains(sound) else { return }
        UserDefaults.standard.set(sound, forKey: Self.soundKey)
        guard !usesCandidateEvents else { return }
        guard hasIdentity && hasConfiguredServer && pushEnabled else { return }
        struct Payload: Encodable { let sound: String }
        do {
            let _: SpyderChatKeysAck = try await perform("/v2/push/preferences", method: "POST",
                    payload: JSONEncoder().encode(Payload(sound: sound)))
            pushStatus = "Звук уведомления сохранён"
            await refreshPushDiagnostics()
        } catch { pushStatus = "Не удалось сохранить звук: " + error.localizedDescription }
    }

    func sendTestPush() async {
        guard !usesCandidateEvents else { return }
        guard pushEnabled && hasIdentity else { return }
        do {
            let _: SpyderChatKeysAck = try await perform("/v2/push/test", method: "POST")
            pushStatus = "Тест поставлен в очередь APNs — проверяем ответ Apple…"
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await refreshPushDiagnostics()
        } catch { pushStatus = "Тест APNs: " + error.localizedDescription }
    }

    func updateDisplayName(_ value: String) async -> Bool {
        let expectedID = identity?.id
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty && cleaned.count <= 36 else {
            errorMessage = "Имя должно содержать от 1 до 36 символов."
            return false
        }
        struct Payload: Encodable { let name: String }
        struct Result: Decodable { let name: String }
        do {
            let response: Result = try await perform("/v2/profile/name", method: "POST",
                 payload: JSONEncoder().encode(Payload(name: cleaned)))
            guard var saved = identity, saved.id == expectedID else { return false }
            saved.name = response.name
            try saveIdentity(saved)
            identity = saved
            myName = saved.name
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func reportPushFailure(_ detail: String) {
        if usesCandidateEvents {
            guard pushEnabled, candidateLease.ticket != nil, !candidateAPNsTokenReady else { return }
            lastPushToken = nil
            schedulePushMaintenance()
            pushStatus = sidText("Не удалось получить токен APNs. Повтори попытку при подключении.", "Could not obtain an APNs token. Retry when connected.", "APNs tokenini olib bo‘lmadi. Ulangach, qayta urining.")
            return
        }
        pushStatus = "APNs: " + detail
    }

    var hasPushGateway: Bool { delivery.build != nil }
    func canOpenNotification(_ ticket: SpyderIdentitySessionTicket) -> Bool {
        guard pushEnabled, isCandidateReady(for: ticket) else { return false }
        return (try? delivery.consented(owner: ticket.identityID)) == true
    }
    var notificationOwner: String? { candidateLease.ticket?.identityID }
    func importPushGrant(_ bytes: Data, for ticket: SpyderIdentitySessionTicket) throws {
        guard !pushEnabled, candidateLease.ticket == ticket else { throw SpyderPushFailure.invalid }
        try delivery.install(bytes, owner: ticket.identityID)
        pushStatus = nil
    }
    func removePushGrant(for ticket: SpyderIdentitySessionTicket) throws {
        guard !pushEnabled, candidateLease.ticket == ticket else { throw SpyderPushFailure.invalid }
        try delivery.remove(owner: ticket.identityID)
        pushStatus = nil
    }
    func beginPushMaintenance(for ticket: SpyderIdentitySessionTicket) async {
        guard !Task.isCancelled, candidateLease.ticket == ticket else { return }
        foregroundPush = ticket
        pushTimer.cancel()
        await resumeCandidatePushRegistration()
    }

    func pausePushMaintenance() {
        foregroundPush = nil
        pushTimer.cancel()
    }

    private func schedulePushMaintenance() {
        pushTimer.cancel()
        guard hasPushGateway, let ticket = foregroundPush, candidateLease.ticket == ticket,
              !pathUnavailable else { return }
        let delay = pushCadence.delay(enabled: pushEnabled, token: candidateAPNsTokenReady,
                                      server: delivery.nextSyncInterval())
        pushTimer.arm(after: delay) { [weak self] in
            guard let self, self.foregroundPush == ticket, self.candidateLease.ticket == ticket,
                  !self.pathUnavailable else { return }
            if self.pushEnabled && !self.candidateAPNsTokenReady {
                await self.resumeCandidatePushRegistration()
            } else {
                await self.syncDelivery()
            }
        }
    }

    func syncDelivery(force: Bool = false) async {
        guard usesCandidateEvents, let ticket = candidateLease.ticket else { return }
        let generation = pushPermissionGeneration
        await delivery.sync(owner: ticket.identityID, enabled: pushEnabled, token: lastPushToken, force: force)
        guard ticket == candidateLease.ticket, generation == pushPermissionGeneration else { return }
        if subscriptionState != delivery.state { subscriptionState = delivery.state }
        schedulePushMaintenance()
    }
    // Only a previously enabled, owner-bound subscription can resume.
    func resumeCandidatePushRegistration(force: Bool = false) async {
        guard usesCandidateEvents, let owner = notificationOwner else { return }
        guard pushEnabled else { await syncDelivery(force: force); return }
        let generation = pushPermissionGeneration
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled, pushEnabled, generation == pushPermissionGeneration, owner == notificationOwner else { return }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            let consent = try? delivery.consented(owner: owner)
            guard consent == true else {
                // Distinguish a missing grant from temporarily unavailable storage.
                if hasPushGateway, consent == false { await disablePush() }
                else { await syncDelivery() }
                return
            }
            if !candidateAPNsTokenReady || force {
                pushCadence.requested()
                UIApplication.shared.registerForRemoteNotifications()
            }
            await syncDelivery(force: force)
        default:
            await disablePush()
            guard owner == notificationOwner, !pushEnabled else { return }
            pushStatus = sidText("Уведомления запрещены в настройках iOS.", "Notifications are disabled in iOS Settings.", "iOS sozlamalarida bildirishnomalar o‘chirilgan.")
        }
    }
    func enablePush() async {
        if usesCandidateEvents {
            guard !pushEnabled, hasPushGateway, let ticket = candidateLease.ticket else { return }
            let generation = UUID(); pushPermissionGeneration = generation
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
                guard !Task.isCancelled, generation == pushPermissionGeneration, candidateLease.ticket == ticket else { return }
                guard allowed else {
                    pushStatus = sidText("Разреши уведомления в настройках iPhone.", "Allow notifications in iPhone Settings.", "iPhone sozlamalarida bildirishnomalarga ruxsat bering.")
                    return
                }
                try delivery.allow(owner: ticket.identityID)
                pushEnabled = true
                UserDefaults.standard.set(true, forKey: SpyderPushOpen.preference)
                pushStatus = nil
                pushCadence.reset()
                pushCadence.requested()
                UIApplication.shared.registerForRemoteNotifications()
                schedulePushMaintenance()
            } catch {
                guard generation == pushPermissionGeneration else { return }
                pushStatus = sidText("Не удалось включить уведомления. Проверь доступ и повтори попытку.", "Cannot enable notifications. Check access and try again.", "Bildirishnomalar yoqilmadi. Ruxsatni tekshirib qayta urining.")
            }
            return
        }
        guard hasIdentity, hasConfiguredServer, personaKind != "private" else {
            pushStatus = "Push доступен только публичной личности: приватные не отправляют APNs-токен"
            return
        }
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            guard allowed else {
                pushStatus = "Разреши уведомления для Spyder в настройках iPhone"
                return
            }
            pushEnabled = true
            lastRegisteredPushToken = nil
            UserDefaults.standard.set(true, forKey: "spyder.chat.push.optin")
            UserDefaults.standard.set(false, forKey: Self.pendingUnregisterKey)
            pushStatus = "Запрашиваем APNs-токен…"
            UIApplication.shared.registerForRemoteNotifications()
            await refreshPushDiagnostics()
        } catch { pushStatus = error.localizedDescription }
    }

    func disablePush() async {
        if usesCandidateEvents {
            pushPermissionGeneration = UUID()
            pushEnabled = false; candidateAPNsTokenReady = false; lastPushToken = nil
            UserDefaults.standard.set(false, forKey: SpyderPushOpen.preference)
            SpyderInboxWake.pending.clear()
            mailboxRecovery.cancel()
            pushTimer.cancel()
            pushCadence.reset()
            UIApplication.shared.unregisterForRemoteNotifications()
            pushStatus = nil
            let center = UNUserNotificationCenter.current()
            let generation = pushPermissionGeneration
            await syncDelivery(force: true)
            let notifications = await center.deliveredNotifications()
            guard generation == pushPermissionGeneration, !pushEnabled else { return }
            let ids = notifications.filter { SpyderPushOpen.accepts($0.request.content.userInfo) }.map { $0.request.identifier }
            center.removeDeliveredNotifications(withIdentifiers: ids)
            return
        }
        guard personaKind != "private" else {
            pushStatus = "У приватной личности нет APNs-подписки"
            return
        }
        lastRegisteredPushToken = nil
        lastPushToken = nil
        pushEnabled = false
        UserDefaults.standard.set(false, forKey: "spyder.chat.push.optin")
        UserDefaults.standard.set(true, forKey: Self.pendingUnregisterKey)
        await retryPushUnregister()
    }

    private func retryPushUnregister() async {
        guard !usesCandidateEvents, UserDefaults.standard.bool(forKey: Self.pendingUnregisterKey),
              !pushEnabled, hasIdentity, hasConfiguredServer else { return }
        do {
            let ack: SpyderChatKeysAck = try await perform("/v2/push/unregister", method: "POST")
            guard ack.status == "unregistered" else { throw SpyderChatNetworkError.invalidResponse }
            UserDefaults.standard.set(false, forKey: Self.pendingUnregisterKey)
            pushStatus = "Уведомления выключены"
            pushRegisteredOnServer = false
        } catch {
            pushStatus = "Не удалось отключить на сервере — повторим при подключении"
        }
    }

    /// Activate immutable encryption keys for older chat profiles after server upgrade.
    private func activateEncryption() async throws {
        guard let currentID = identity?.id else { throw SpyderChatNetworkError.missingAccount }
        try await verifyExpectedServer()
        guard currentID == identity?.id else { throw SpyderChatNetworkError.missingAccount }
        let keys = try SpyderMessageCrypto.localKeys(personaID: currentID)
        let ack: SpyderChatKeysAck = try await perform("/v2/keys/activate", method: "POST", payload: JSONEncoder().encode(keys))
        guard ack.status == "active" || ack.status == "already_active" else {
            throw SpyderChatNetworkError.invalidResponse
        }
        guard currentID == identity?.id else { throw SpyderChatNetworkError.missingAccount }
        encryptionReady = true
    }

    private func fetchPeerKeys(_ peer: String) async throws -> SpyderPeerKeys {
        let expectedID = identity?.id
        guard peer.count == 32, peer.allSatisfy({ $0.isHexDigit }) else { throw SpyderChatNetworkError.invalidResponse }
        let response: SpyderChatPeerKeyResponse = try await perform("/v2/keys?peer=\(peer)")
        guard expectedID == identity?.id else { throw SpyderChatNetworkError.missingAccount }
        try SpyderMessageCrypto.verifyAndPin(response.keys, server: serverAddress, peer: peer, personaID: expectedID)
        peerFingerprints[peer] = SpyderMessageCrypto.fingerprint(response.keys)
        return response.keys
    }

    /// Removal revokes the contact link server-side. Locally cached plaintext is forgotten.
    func block(_ peer: String) async -> Bool {
        if usesCandidateEvents { return await changeNativeState(peer: peer, change: .blockContact(true)) }
        do {
            struct Payload: Encodable { let peer_id: String }
            let _: SpyderChatKeysAck = try await perform("/v2/contacts/block", method: "POST",
                payload: JSONEncoder().encode(Payload(peer_id: peer)))
            messageByPeer.removeValue(forKey: peer)
            encryptedCache.removeValue(forKey: peer)
            peerFingerprints.removeValue(forKey: peer)
            await refresh()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func refresh() async {
        if SpyderMessengerCutoverPolicy.candidate {
            await refreshCandidate(); return
        }
        reloadLocalPersonaMetadata()
        guard !refreshing else { return }
        let expectedIdentity = identity?.id
        guard hasIdentity else { await probeServer(); return }
        refreshing = true
        defer { refreshing = false }
        do {
            try configureServer()
            // Recheck the server when a request fails; avoid reactivating keys on every poll.
            if !encryptionReady { try await activateEncryption() }
            let result: SpyderChatList = try await perform("/v1/contacts")
            guard !Task.isCancelled, expectedIdentity == identity?.id else { return }
            contacts = result.contacts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            contactPreferences = result.preferences ?? [:]
            requests = result.requests
            inviteCode = result.invite_code
            struct Privacy: Decodable { let mode: SpyderPersonaPrivacy; let discoverable: Bool }
            let privacy: Privacy = try await perform("/v4/profile/privacy")
            guard !Task.isCancelled, expectedIdentity == identity?.id else { return }
            discoverable = privacy.discoverable
            personaPrivacy = privacy.mode
            if var current = identity, current.privacyMode != privacy.mode {
                current.privacyMode = privacy.mode
                try saveIdentity(current)
                identity = current
            }
            if persistsSelection { await retryPushUnregister() }
            connected = true
            serverStatus = nil
            await loadConversationSummaries()
            // An APNs registration request made while offline needs another attempt.
            if pushEnabled, personaKind != "private", let token = lastPushToken, lastRegisteredPushToken != token {
                await registerPushToken(token)
            }
        } catch {
            guard !Task.isCancelled, expectedIdentity == identity?.id else { return }
            connected = false
            encryptionReady = false
            serverStatus = "Не удалось подключиться: " + error.localizedDescription
        }
    }

    func updateDiscovery(_ enabled: Bool) async {
        _ = await setPersonaPrivacy(enabled ? .public : .private)
    }

    @discardableResult
    func setPersonaPrivacy(_ mode: SpyderPersonaPrivacy) async -> Bool {
        guard let own = identity else { return false }
        do {
            struct Privacy: Codable { let mode: SpyderPersonaPrivacy; let discoverable: Bool? }
            let result: Privacy = try await perform("/v4/profile/privacy", method: "POST",
                payload: JSONEncoder().encode(Privacy(mode: mode, discoverable: nil)))
            guard identity?.id == own.id, var current = identity else { return false }
            personaPrivacy = result.mode; discoverable = result.discoverable ?? false
            current.privacyMode = result.mode
            try saveIdentity(current); identity = current
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func savePersonaStyle(_ value: SpyderPersonaStylePreferences,
                          motion: SpyderAvatarMotion, accent: SpyderSignalAccent) async -> Bool {
        guard let own = identity else { return false }
        guard await updateProfile(bio: myBio, status: myStatus, motion: motion, accent: accent),
              identity?.id == own.id else { return false }
        let style = value.normalized
        SpyderPersonaStyleStore.save(style, persona: own.id, server: own.server ?? serverAddress)
        personaStyle = style
        var appearance = SpyderChatAppearanceStore.load(persona: own.id)
        appearance.wallpaper = style.wallpaper
        SpyderChatAppearanceStore.save(appearance, persona: own.id)
        return true
    }

    private func reloadLocalPersonaMetadata() {
        if let data = SpyderChatKeychain.load(account: SpyderChatKeychain.indexAccount),
           let list = try? JSONDecoder().decode([String].self, from: data), list.first == primaryID,
           list != personaIDs { personaIDs = Array(list.prefix(8)) }
        guard let own = identity,
              let data = SpyderChatKeychain.load(account: identityAccount(for: own.id)),
              let record = try? JSONDecoder().decode(SpyderChatIdentity.self, from: data), record.id == own.id,
              SpyderChatEndpoint.normalized(record.server ?? serverAddress) == SpyderChatEndpoint.normalized(serverAddress) else { return }
        identity = record
        myName = record.name; myUsername = record.username ?? ""
        myBio = record.bio ?? ""; myStatus = record.status ?? ""; myAvatar = record.avatar
        personaPrivacy = record.privacyMode ?? .private
        personaStyle = SpyderPersonaStyleStore.load(persona: record.id, server: record.server ?? serverAddress)
    }

    func resumeDecryption() {
        // A child conversation must not reopen the native provider after lock.
        if !usesCandidateEvents { decryptionAllowed = true }
    }

    func clearDecryptedCache() {
        cacheEpoch += 1
        decryptionAllowed = false
        encryptedCache = [:]
        messageByPeer = [:]
        conversationPreviews = [:]; previewMessageIDs = [:]
        searchResults = []
        if SpyderMessengerCutoverPolicy.candidate {
            candidateRefreshToken = nil; refreshing = false; candidateStarting = false
            cancelNetworkRecovery()
            recovery = SpyderRecoveryWorker()
            pushRecovery = SpyderRecoveryWorker()
            recoveryFailed = false; refreshRequested = false
            requestGeneration = UUID(); messageRequests = []; requestRefreshFailed = false
            requestsInFlight.removeAll(); contactRecovery = .complete
            inboxReadFailed = false
            nativeWindows.removeAll()
            nativeLoads = SpyderNativeLoadOrder()
            nativeReads = SpyderNativeReadLedger()
            nativeChatState = [:]; nativeStateBusy = []; nativeActionBusy = []; nativeMoreHistory = []
            searchGeneration = UUID(); searching = false; pendingRead = []; acknowledgedRead = []
            conversations = []; contacts = []; requests = []; contactPreferences = [:]; lastConnectedPerson = nil
            activePersonaID = nil; personaIDs = []; hasIdentity = false; connected = false; encryptionReady = false
            myName = ""; myUsername = ""; myBio = ""; myStatus = ""; myAvatar = nil
            pendingInviteCode = nil; errorMessage = nil; serverStatus = nil
        }
    }

    func claimUsername(_ value: String) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate { errorMessage = SpyderMessengerCutoverPolicy.Failure.unsupported.localizedDescription; return false }
        let expectedID = identity?.id
        do {
            struct Payload: Encodable { let username: String }
            struct Ack: Decodable { let username: String }
            let handle = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "@", with: "")
            let ack: Ack = try await perform("/v1/profile/username", method: "POST", payload: JSONEncoder().encode(Payload(username: handle)))
            guard var current = identity, current.id == expectedID else { return false }
            current.username = ack.username
            try saveIdentity(current)
            identity = current
            myUsername = ack.username
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    // Returning scoped results keeps a cancelled directory search or another
    // window from supplying the recipient of this conversation.
    private func currentNative(_ epoch: Int, owner: String?) throws -> SpyderNativeWalletBackend {
        guard !Task.isCancelled, candidateReady, candidateCurrent(epoch, owner),
              let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        return native
    }

    func searchCandidateDirectory(prefix: String, requiredEpoch: Int) async throws -> [SpyderChatPerson] {
        let owner = activePersonaID
        let native = try currentNative(requiredEpoch, owner: owner)
        let results = try await native.search(prefix: prefix)
        guard try currentNative(requiredEpoch, owner: owner) === native else { throw SpyderFirstMessageError.identityChanged }
        return results
    }

    func openCandidateChat(name: String, expectedIdentity: String, requiredEpoch: Int, reviewingBlocked: Bool = false) async throws -> SpyderChatPerson {
        let owner = activePersonaID
        let native = try currentNative(requiredEpoch, owner: owner)
        let person = try await native.prepareConversation(name: name, expectedIdentity: expectedIdentity, reviewingBlocked: reviewingBlocked)
        guard try currentNative(requiredEpoch, owner: owner) === native, person.id == expectedIdentity,
              person.id != owner else { throw SpyderFirstMessageError.identityChanged }
        publishCandidateContact(person)
        return person
    }

    private func publishCandidateContact(_ person: SpyderChatPerson) {
        if let i = contacts.firstIndex(where: { $0.id == person.id }) {
            if contacts[i] != person { contacts[i] = person }
        } else { contacts.append(person) }
        requestGeneration = UUID()
        messageRequests.removeAll { $0.identity == person.id }
    }

    func establishCandidateSession(peer: String, requiredEpoch: Int) async throws {
        let owner = activePersonaID
        let native = try currentNative(requiredEpoch, owner: owner)
        guard contacts.contains(where: { $0.id == peer }) else { throw SpyderFirstMessageError.identityChanged }
        try await native.establishSession(peer: peer)
        guard try currentNative(requiredEpoch, owner: owner) === native else { throw SpyderFirstMessageError.identityChanged }
    }

    func retryContactRestore(requiredEpoch: Int) async {
        guard let native = try? currentNative(requiredEpoch, owner: activePersonaID) else { return }
        native.retryKnownContacts(immediately: true)
        contactRecovery = native.restorationStatus
        await refresh()
    }

    private func refreshMessageRequests(_ native: SpyderNativeWalletBackend, epoch: Int, owner: String) async {
        guard !Task.isCancelled, candidateCurrent(epoch, owner) else { return }
        let generation = UUID()
        requestGeneration = generation
        func stillCurrent() -> Bool {
            !Task.isCancelled && generation == requestGeneration && candidateCurrent(epoch, owner)
                && SpyderMessengerCandidateRegistry.provider === native
        }
        do {
            let rows = try await native.messageRequests()
            guard stillCurrent() else { return }
            if rows != messageRequests { messageRequests = rows }
            if requestRefreshFailed { requestRefreshFailed = false }
        } catch {
            // An unavailable request index cannot take a working journal offline.
            if stillCurrent(), !requestRefreshFailed { requestRefreshFailed = true }
        }
    }

    func previewMessageRequest(_ request: SpyderMessageRequest, requiredEpoch: Int) async throws -> (String, Bool) {
        let owner = activePersonaID
        let native = try currentNative(requiredEpoch, owner: owner)
        guard messageRequests.contains(request) else { throw SpyderFirstMessageError.invalidRequest }
        let result = try await native.requestPreview(request)
        guard try currentNative(requiredEpoch, owner: owner) === native, messageRequests.contains(request)
            else { throw SpyderFirstMessageError.invalidRequest }
        return result
    }

    func resolveMessageRequest(_ request: SpyderMessageRequest, decision: SpyderRequestDecision,
                               requiredEpoch: Int) async throws -> SpyderChatPerson? {
        let owner = activePersonaID
        let native = try currentNative(requiredEpoch, owner: owner)
        guard messageRequests.contains(request), requestsInFlight.insert(request.identity).inserted else {
            throw SpyderFirstMessageError.invalidRequest
        }
        defer { if cacheEpoch == requiredEpoch { requestsInFlight.remove(request.identity) } }
        let person = try await native.decide(request, decision: decision)
        guard try currentNative(requiredEpoch, owner: owner) === native else { throw SpyderFirstMessageError.identityChanged }
        requestGeneration = UUID()
        messageRequests.removeAll { $0.handle == request.handle }
        if let person {
            guard decision == .accept, person.id == request.identity else { throw SpyderFirstMessageError.identityChanged }
            publishCandidateContact(person)
        }
        return person
    }

    func searchUsers(_ term: String) async {
        if SpyderMessengerCutoverPolicy.candidate {
            guard candidateCurrent(cacheEpoch, activePersonaID), !Task.isCancelled else { return }
            let run = UUID(); searchGeneration = run; searchResults = []; searching = true
            if term.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 { searching = false; return }
            let epoch = cacheEpoch, owner = activePersonaID
            defer { if searchGeneration == run { searching = false } }
            do {
                let q = try SpyderMessengerCutoverPolicy.name(term, prefix: true)
                let backend = try SpyderMessengerCandidateRegistry.require()
                let results = try await backend.search(prefix: q)
                guard searchGeneration == run, candidateCurrent(epoch, owner), !Task.isCancelled else { return }
                searchResults = Array(results.prefix(50))
            } catch SpyderMessengerCutoverPolicy.Failure.invalidName { /* partial/invalid search is not an alert */ } catch { if searchGeneration == run && candidateCurrent(epoch, owner) { errorMessage = error.localizedDescription } }
            return
        }
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "@", with: "")
        let run = UUID(); searchGeneration = run
        let expectedID = identity?.id
        searchResults = []
        guard q.count >= 2, q.range(of: "^[a-z][a-z0-9_]{1,19}$", options: .regularExpression) != nil else {
            searching = false; return
        }
        searching = true
        defer { if searchGeneration == run { searching = false } }
        do {
            guard let escaped = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return }
            let response: SpyderChatSearchResult = try await perform("/v1/users/search?q=\(escaped)")
            guard !Task.isCancelled, searchGeneration == run, expectedID == identity?.id else { return }
            searchResults = response.users
            connected = true
        } catch {
            guard !Task.isCancelled, searchGeneration == run, expectedID == identity?.id else { return }
            searchResults = []; errorMessage = error.localizedDescription
        }
    }

    func inviteUsername(_ username: String, expectedIdentity: String? = nil) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate {
            let epoch = cacheEpoch, owner = activePersonaID
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }
            do {
                let name = try SpyderMessengerCutoverPolicy.name(username, prefix: false)
                let backend = try SpyderMessengerCandidateRegistry.require()
                let person = try await backend.connect(name: name, expectedIdentity: expectedIdentity)
                guard expectedIdentity == nil || person.id == expectedIdentity else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }
                lastConnectedPerson = person
                if !contacts.contains(where: { $0.id == person.id }) { contacts.append(person) }
                return true
            } catch { if candidateCurrent(epoch, owner) { errorMessage = error.localizedDescription }; return false }
        }
        let expected = identity?.id
        do {
            struct Payload: Encodable { let username: String }
            struct Ack: Decodable { let status: String }
            let ack: Ack = try await perform("/v3/contacts/connect", method: "POST", payload: JSONEncoder().encode(Payload(username: username)))
            guard expected == identity?.id else { return false }
            guard ["connected", "already_connected"].contains(ack.status) else {
                errorMessage = "Обнови сервер Spyder Chat для мгновенного подключения"
                return false
            }
            await refresh()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func invite(_ code: String) async -> Bool {
        guard await connectInvite(code) != nil else { return false }
        await refresh()
        return true
    }

    /// Return the authenticated server response immediately; the contact refresh
    /// must never delay or replace the result of this particular Touch exchange.
    func connectInvite(_ code: String) async -> SpyderChatPerson? {
        let expected = identity?.id
        let origin = serverAddress
        let epoch = cacheEpoch
        func current() -> Bool { expected != nil && expected == identity?.id && origin == serverAddress && epoch == cacheEpoch && !Task.isCancelled }
        guard current() else { return nil }
        lastConnectedPerson = nil
        errorMessage = nil
        guard let parsed = SpyderInviteLink.code(from: code) else {
            errorMessage = "Нужен код из 24 символов или ссылка Spyder"
            return nil
        }
        do {
            struct Payload: Encodable { let code: String }
            struct Ack: Decodable { let status: String; let peer: SpyderChatPerson? }
            let ack: Ack = try await perform("/v3/contacts/connect", method: "POST", payload: JSONEncoder().encode(Payload(code: parsed)))
            guard current() else { return nil }
            guard ["connected", "already_connected"].contains(ack.status), let peer = ack.peer,
                  !peer.id.isEmpty, peer.id != expected else {
                errorMessage = "Сервер не подтвердил личность собеседника. Проверь версию Spyder Chat."
                return nil
            }
            lastConnectedPerson = peer
            contacts.removeAll { $0.id == peer.id }
            contacts.append(peer)
            contacts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return peer
        } catch {
            if current() { errorMessage = error.localizedDescription }
            return nil
        }
    }

    func setContactPreferences(peer: String, muted: Bool, hidden: Bool) async {
        guard !usesCandidateEvents else { return }
        let expected = identity?.id
        do {
            struct Payload: Encodable { let peer_id: String; let muted: Bool; let hidden: Bool }
            let _: SpyderChatKeysAck = try await perform("/v3/contacts/preferences", method: "POST",
                payload: JSONEncoder().encode(Payload(peer_id: peer, muted: muted, hidden: hidden)))
            guard expected == identity?.id else { return }
            contactPreferences[peer] = SpyderContactPreferences(muted: muted, hidden: hidden)
            await loadConversationSummaries()
        } catch { errorMessage = error.localizedDescription }
    }

    func loadInviteSettings() async {
        let expected = identity?.id
        do {
            struct Privacy: Decodable { let limit_unknown: Bool }
            struct History: Decodable { let events: [SpyderInviteEvent] }
            let privacy: Privacy = try await perform("/v3/contacts/privacy")
            let history: History = try await perform("/v3/invites/history")
            guard identity?.id == expected else { return }
            limitUnknownContacts = privacy.limit_unknown
            inviteHistory = history.events
        } catch { errorMessage = error.localizedDescription }
    }

    func setLimitUnknownContacts(_ enabled: Bool) async {
        let expected = identity?.id
        do {
            struct Privacy: Codable { let limit_unknown: Bool }
            let result: Privacy = try await perform("/v3/contacts/privacy", method: "POST",
                payload: JSONEncoder().encode(Privacy(limit_unknown: enabled)))
            guard identity?.id == expected else { return }
            limitUnknownContacts = result.limit_unknown
        } catch { errorMessage = error.localizedDescription }
    }

    func accept(_ person: SpyderChatPerson) async {
        do {
            struct Payload: Encodable { let from_id: String }
            struct Ack: Decodable { let status: String }
            let _: Ack = try await perform("/v1/invites/accept", method: "POST", payload: JSONEncoder().encode(Payload(from_id: person.id)))
            await refresh()
            SpyderSonicPlayer.shared.playConnect()
        } catch { errorMessage = error.localizedDescription }
    }

    func loadMessages(peer: String, onlyIfChanged: Bool = false) async {
        if SpyderMessengerCutoverPolicy.candidate {
            let epoch = cacheEpoch, owner = activePersonaID
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return }
            let load = nativeLoads.begin(.history(peer))
            do {
                let backend = try SpyderMessengerCandidateRegistry.require()
                // A provider-wide event may concern another conversation
                // or only live activity. Never reuse an old owner's window.
                let window = try await (backend as? SpyderNativeWalletBackend)?.window(peer: peer)
                guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .history(peer)) else { return }
                if onlyIfChanged, let window, nativeWindows[peer] == window, messageByPeer[peer] != nil { return }
                let history = try await backend.history(peer: peer)
                guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .history(peer)) else { return }
                nativeWindows[peer] = window
                // Backend only supplies authenticated records. Defense in depth:
                // reject records crossing the selected conversation or account.
                let valid = history.filter { $0.verified && (($0.sender_id == peer && $0.recipient_id == owner) || ($0.sender_id == owner && $0.recipient_id == peer)) }
                nativeReads.reconcile(peer: peer, history: valid)
                if messageByPeer[peer] != valid { messageByPeer[peer] = valid }
                let more = (backend as? SpyderNativeWalletBackend)?.canLoadOlder(peer: peer) == true
                if more != nativeMoreHistory.contains(peer) {
                    if more { nativeMoreHistory.insert(peer) } else { nativeMoreHistory.remove(peer) }
                }
            } catch is CancellationError { return }
            catch {
                if candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .history(peer)) {
                    errorMessage = error.localizedDescription
                }
            }
            return
        }
        let epoch = cacheEpoch
        guard decryptionAllowed, hasIdentity, let own = identity else { return }
        do {
            try await activateEncryption()
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            let keys = try await fetchPeerKeys(peer)
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            let result: SpyderChatHistory = try await perform("/v3/messages?peer=\(peer)")
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            var seen: Set<String> = []
            let encrypted = result.messages.filter { seen.insert($0.id).inserted }
            let previous = Dictionary((messageByPeer[peer] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            var displayed: [SpyderServerMessage] = []
            var delivered: [String] = []
            for item in encrypted {
                guard (item.sender_id == peer && item.recipient_id == own.id) ||
                      (item.sender_id == own.id && item.recipient_id == peer) else { continue }
                let plaintext: String
                var verified = true
                do {
                    if encryptedCache[peer]?[item.id] == item, let cached = previous[item.id], cached.verified {
                        plaintext = cached.text
                    } else { plaintext = try SpyderMessageCrypto.open(item, myID: own.id, peerKeys: keys, personaID: own.id) }
                    if item.recipient_id == own.id && item.delivered_at == nil { delivered.append(item.id) }
                } catch {
                    verified = false
                    plaintext = "🔒 Невозможно подтвердить или расшифровать сообщение"
                }
                displayed.append(SpyderServerMessage(id: item.id, client_id: item.client_id,
                    sender_id: item.sender_id, recipient_id: item.recipient_id,
                    text: plaintext, created_at: item.created_at,
                    delivered_at: item.delivered_at, read_at: item.read_at, verified: verified))
            }
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            messageByPeer[peer] = displayed
            encryptedCache[peer] = Dictionary(encrypted.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for start in stride(from: 0, to: delivered.count, by: 100) {
                guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
                _ = await acknowledge(peer: peer, delivered: Array(delivered[start..<min(start + 100, delivered.count)]), read: [])
            }
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            connected = true
            encryptionReady = true
        } catch {
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch, decryptionAllowed else { return }
            connected = false
            errorMessage = error.localizedDescription
        }
    }

    // Media is bound to the current verified conversation; never upload the file key.
    private func mediaRequest(_ path: String, method: String, body: Data? = nil) throws -> URLRequest {
        guard let own = identity, decryptionAllowed,
              SpyderChatEndpoint.normalized(own.server ?? serverAddress) == SpyderChatEndpoint.normalized(serverAddress) else { throw SpyderChatAttachment.Error.stale }
        var request = URLRequest(url: try endpoint(path)); request.httpMethod = method
        request.timeoutInterval = 60; request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(own.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        if let body { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type"); request.httpBody = body }
        return request
    }

    var attachmentLimit: Int { usesCandidateEvents ? SpyderNativeAttachmentInfo.maxBytes : SpyderChatAttachment.maxBytes }
    func mediaSupported() async -> Bool {
        if usesCandidateEvents {
            return candidateReady && SpyderMessengerCandidateRegistry.provider is SpyderNativeWalletBackend
        }
        struct Capabilities: Decodable { let version: Int; let max_bytes: Int; let retention_days: Int }
        let expected = identity?.id, origin = serverAddress
        guard let caps: Capabilities = try? await perform("/v4/media/capabilities"), expected != nil,
              identity?.id == expected, serverAddress == origin, !Task.isCancelled else { return false }
        return caps.version == 1 && caps.max_bytes >= SpyderChatAttachment.maxBytes && caps.retention_days >= 7
    }

    func sendAttachment(to peer: String, data: Data, kind: SpyderChatAttachment.Kind, name: String, clientID: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), requiredEpoch: Int? = nil) async throws {
        if usesCandidateEvents {
            let epoch = cacheEpoch, owner = activePersonaID
            guard requiredEpoch == epoch, candidateReady, candidateCurrent(epoch, owner), !Task.isCancelled,
                  let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { throw SpyderChatAttachment.Error.stale }
            let mediaKind: SpyderNativeWalletBackend.AttachmentKind
            switch kind { case .photo: mediaKind = .photo; case .video: mediaKind = .video; case .audio: mediaKind = .voice; case .document: mediaKind = .document }
            let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            _ = try await native.sendAttachment(peer: peer, clientID: clientID, kind: mediaKind, filename: name, mime: mime, data: data)
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
            await loadMessages(peer: peer)
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
            return
        }
        try SpyderMessengerCutoverPolicy.requireLegacy()
        guard let owner = identity?.id, decryptionAllowed else { throw SpyderChatAttachment.Error.stale }
        let epoch = cacheEpoch
        let (item, encrypted) = try SpyderChatAttachment.prepare(data, kind: kind, name: name)
        guard let payload = item.payload else { throw SpyderChatAttachment.Error.invalid }
        try await activateEncryption()
        guard owner == identity?.id, epoch == cacheEpoch, decryptionAllowed, !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
        _ = try await fetchPeerKeys(peer)
        guard owner == identity?.id, epoch == cacheEpoch, decryptionAllowed, !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
        let path = "/v4/media/blob?id=\(item.id.uuidString.lowercased())&owner=\(owner)&peer=\(peer)"
        let (_, response) = try await URLSession.shared.data(for: mediaRequest(path, method: "POST", body: encrypted))
        guard (response as? HTTPURLResponse)?.statusCode == 201 else { throw SpyderChatAttachment.Error.unavailable }
        guard owner == identity?.id, epoch == cacheEpoch, decryptionAllowed, !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
        guard await sendMessage(to: peer, text: payload, requiredEpoch: epoch) else { throw SpyderChatAttachment.Error.unavailable }
    }

    /// Explicit pull of encrypted chunks. Closing the preview cancels polling;
    /// the durable verified chunks remain available for a later retry.
    func downloadNativeAttachment(message: SpyderServerMessage, peer: String, requiredEpoch: Int? = nil, progress: (Int, Int) -> Void) async throws -> Data {
        let epoch = cacheEpoch, owner = activePersonaID
        guard usesCandidateEvents, requiredEpoch == epoch, candidateCurrent(epoch, owner), let owner,
              let info = message.nativeAttachment, info.valid, message.verified, message.hasAttachment == true,
              (message.sender_id == owner && message.recipient_id == peer) || (message.sender_id == peer && message.recipient_id == owner),
              let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { throw SpyderChatAttachment.Error.stale }
        func checkScope() throws {
            guard candidateCurrent(epoch, owner), !Task.isCancelled,
                  messageByPeer[peer]?.contains(where: { $0.id == message.id && $0.verified && $0.sender_id == message.sender_id && $0.recipient_id == message.recipient_id && $0.nativeAttachment == info }) == true else { throw SpyderChatAttachment.Error.stale }
        }
        try checkScope()
        let outgoing = message.sender_id == owner
        let bytes = try await native.downloadAttachment(peer: peer, id: message.id, outgoing: outgoing, info: info) { done, total in
            try checkScope(); progress(done, total)
        }
        try checkScope()
        return bytes
    }

    func downloadAttachment(_ item: SpyderChatAttachment, message: SpyderServerMessage, peer: String) async throws -> Data {
        try SpyderMessengerCutoverPolicy.requireLegacy()
        guard let own = identity?.id, decryptionAllowed, message.verified,
              messageByPeer[peer]?.contains(where: { $0.id == message.id && $0.verified && $0.text == message.text && $0.sender_id == message.sender_id && $0.recipient_id == message.recipient_id }) == true, SpyderChatAttachment.decode(message.text) == item,
              (message.sender_id == own && message.recipient_id == peer) || (message.sender_id == peer && message.recipient_id == own) else { throw SpyderChatAttachment.Error.stale }
        let epoch = cacheEpoch
        let path = "/v4/media/blob?id=\(item.id.uuidString.lowercased())&owner=\(message.sender_id)&peer=\(message.recipient_id)"
        let (bytes, response) = try await URLSession.shared.bytes(for: mediaRequest(path, method: "GET"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SpyderChatAttachment.Error.unavailable }
        var encrypted = Data(); encrypted.reserveCapacity(item.count + 28)
        for try await byte in bytes { guard encrypted.count < item.count + 28 else { throw SpyderChatAttachment.Error.invalid }; encrypted.append(byte) }
        guard own == identity?.id, epoch == cacheEpoch, decryptionAllowed, !Task.isCancelled else { throw SpyderChatAttachment.Error.stale }
        return try item.open(encrypted)
    }

    func sendMessage(to peer: String, text: String, clientID: String = UUID().uuidString.lowercased(),
                     requiredEpoch: Int? = nil, replyTo: String? = nil, persistDraft: Bool = false) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate {
            let epoch = cacheEpoch, owner = activePersonaID
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidateCurrent(epoch, owner), requiredEpoch == nil || requiredEpoch == epoch,
                  !clean.isEmpty, clean.utf8.count <= 10_000, !Task.isCancelled else { return false }
            do {
                let backend = try SpyderMessengerCandidateRegistry.require()
                if persistDraft {
                    guard requiredEpoch == epoch, let native = backend as? SpyderNativeWalletBackend else { return false }
                    let write = nativeLoads.begin(.draft(peer))
                    while nativeStateBusy.contains(peer) {
                        guard nativeLoads.owns(write, .draft(peer)), await waitNativeState(peer: peer, epoch: epoch) else { return false }
                    }
                    guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(write, .draft(peer)) else { return false }
                    nativeStateBusy.insert(peer)
                    defer { if epoch == cacheEpoch { nativeStateBusy.remove(peer) } }
                    let state = try await native.sendComposerDraft(peer: peer, text: clean, reply: replyTo, clientID: clientID,
                        authorized: {
                            self.candidateCurrent(epoch, owner) && self.nativeLoads.owns(write, .draft(peer)) && !Task.isCancelled
                        }, saved: { self.nativeChatState[peer] = $0 })
                    if candidateCurrent(epoch, owner), nativeLoads.owns(write, .draft(peer)) {
                        // A known commit cannot become a send failure. If
                        // refresh failed, evict its staged draft immediately.
                        nativeChatState[peer] = state
                    }
                } else if let replyTo {
                    guard let native = backend as? SpyderNativeWalletBackend else { throw SpyderMessengerCutoverPolicy.Failure.unsupported }
                    try await native.sendReply(peer: peer, text: clean, reply: replyTo, clientID: clientID)
                } else { try await backend.send(peer: peer, text: clean, clientID: clientID) }
                guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }
                await loadMessages(peer: peer)
                return candidateCurrent(epoch, owner) && !Task.isCancelled // durable commit, not a recipient ACK
            } catch {
                // The composer presents an inline retry for this attempt.
                if !persistDraft && candidateCurrent(epoch, owner) { errorMessage = error.localizedDescription }
                return false
            }
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let own = identity else { return false }
        guard clean.count <= 2000, clean.utf8.count <= 10000 else {
            errorMessage = "Сообщение превышает допустимый размер."
            return false
        }
        let origin = serverAddress
        let epoch = cacheEpoch
        func sameContext() -> Bool { own.id == identity?.id && origin == serverAddress && epoch == cacheEpoch && !Task.isCancelled && (requiredEpoch == nil || (requiredEpoch == cacheEpoch && decryptionAllowed)) }
        guard sameContext() else { return false }
        do {
            try await activateEncryption()
            guard sameContext() else { return false }
            let keys = try await fetchPeerKeys(peer)
            guard sameContext() else { return false }
            let cipher = try SpyderMessageCrypto.seal(clean, sender: own.id, recipient: peer,
                                                       peerKeys: keys, clientID: clientID, personaID: own.id)
            struct Ack: Decodable { let status: String }
            let result: Ack = try await perform("/v2/messages", method: "POST", payload: JSONEncoder().encode(cipher))
            guard result.status == "sent" || result.status == "already_sent" else { throw SpyderChatNetworkError.invalidResponse }
            // A confirmed server acknowledgement must not be treated as a failed send
            // merely because the user left the conversation while it was in flight.
            if sameContext() { await loadMessages(peer: peer) }
            return true
        } catch { if sameContext() { errorMessage = error.localizedDescription }; return false }
    }

    func loadConversationSummaries() async {
        if SpyderMessengerCutoverPolicy.candidate {
            let epoch = cacheEpoch, owner = activePersonaID
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return }
            let load = nativeLoads.begin(.inbox)
            do {
                let backend = try SpyderMessengerCandidateRegistry.require()
                let items = try await backend.conversations()
                guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .inbox) else { return }
                var nextPreferences: [String: SpyderContactPreferences] = [:]
                var nextPreviews: [String: String] = [:]
                for item in items {
                    nextPreferences[item.peer.id] = item.preferences
                    nextPreviews[item.peer.id] = item.nativeLastMessage.map { ($0.sender_id == owner ? sidText("Ты · ", "You · ", "Siz · ") : "") + $0.text }
                }
                // Publish one complete snapshot. Never suspend with previews
                // from two generations mixed in the same dictionary.
                if !conversations.elementsEqual(items, by: { a, b in
                    a.peer == b.peer && a.preferences == b.preferences && a.last_message == nil && b.last_message == nil &&
                    a.unread_count == b.unread_count && a.online == b.online && a.typing == b.typing && a.nativeLastMessage == b.nativeLastMessage
                }) { conversations = items }
                if contactPreferences != nextPreferences { contactPreferences = nextPreferences }
                if conversationPreviews != nextPreviews { conversationPreviews = nextPreviews }
                var failed = false
                if let native = backend as? SpyderNativeWalletBackend {
                    // Publish new states in small groups. Do not overwrite a
                    // local edit or an open composer's newer draft.
                    for start in stride(from: 0, to: items.count, by: 8) {
                        var batch: [String: SpyderNativeWalletBackend.LocalState] = [:]
                        for item in items[start..<min(start + 8, items.count)] {
                            let id = item.peer.id
                            guard nativeChatState[id] == nil, !nativeStateBusy.contains(id) else { continue }
                            guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .inbox) else { return }
                            do { batch[id] = try await native.localState(peer: id) } catch { failed = true }
                        }
                        guard candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .inbox) else { return }
                        let fresh = batch.filter { nativeChatState[$0.key] == nil && !nativeStateBusy.contains($0.key) }
                        if !fresh.isEmpty { nativeChatState.merge(fresh) { newer, _ in newer } }
                    }
                }
                if inboxReadFailed != failed { inboxReadFailed = failed }
            } catch {
                if candidateCurrent(epoch, owner), !Task.isCancelled, nativeLoads.owns(load, .inbox), !inboxReadFailed {
                    inboxReadFailed = true
                }
            }
            return
        }
        let epoch = cacheEpoch
        guard let own = identity else { return }
        do {
            struct Result: Decodable { let conversations: [SpyderConversationSummary] }
            let result: Result = try await perform("/v3/conversations")
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch else { return }
            conversations = result.conversations
            for item in result.conversations {
                contactPreferences[item.peer.id] = item.preferences
                guard let message = item.last_message else {
                    conversationPreviews[item.peer.id] = nil; previewMessageIDs[item.peer.id] = nil
                    continue
                }
                guard decryptionAllowed, previewMessageIDs[item.peer.id] != message else { continue }
                let preview: String
                do {
                    let keys = try await fetchPeerKeys(item.peer.id)
                    guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch else { return }
                    let text = try SpyderMessageCrypto.open(message, myID: own.id, peerKeys: keys, personaID: own.id)
                    let displayed = text
                    preview = (message.sender_id == own.id ? "Ты: " : "") + displayed
                } catch {
                    guard !Task.isCancelled else { return }
                    preview = "🔒 Зашифрованное сообщение"
                }
                guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch else { return }
                conversationPreviews[item.peer.id] = preview
                previewMessageIDs[item.peer.id] = message
            }
        } catch {
            guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch else { return }
            serverStatus = "Не удалось обновить список переписок: " + error.localizedDescription
        }
    }

    private func acknowledge(peer: String, delivered: [String], read: [String]) async -> Bool {
        do {
            struct Payload: Encodable { let peer_id: String; let delivered_ids: [String]; let read_ids: [String] }
            let _: SpyderChatKeysAck = try await perform("/v3/messages/ack", method: "POST",
                payload: JSONEncoder().encode(Payload(peer_id: peer, delivered_ids: delivered, read_ids: read)))
            return true
        } catch { return false } // Retried on the next foreground poll; never invent a receipt.
    }

    func markRead(peer: String, visibleIDs: Set<String>, requiredEpoch: Int? = nil) async {
        if SpyderMessengerCutoverPolicy.candidate {
            let epoch = cacheEpoch, owner = activePersonaID
            guard requiredEpoch == epoch, candidateCurrent(epoch, owner), !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            let visible = Set((messageByPeer[peer] ?? []).filter { $0.verified && $0.sender_id == peer && $0.recipient_id == owner && $0.read_at == nil && visibleIDs.contains($0.id) }.map(\.id))
            let ids = nativeReads.begin(peer: peer, ids: visible)
            guard !ids.isEmpty else { return }
            var committed: Set<String> = []
            defer { if cacheEpoch == epoch { nativeReads.finish(peer: peer, requested: ids, committed: committed) } }
            do {
                let provider = try SpyderMessengerCandidateRegistry.require()
                if let native = provider as? SpyderNativeWalletBackend {
                    committed = try await native.markReadConfirmed(peer: peer, ids: ids) {
                        self.candidateCurrent(epoch, owner) && UIApplication.shared.applicationState == .active && !Task.isCancelled
                    }
                } else {
                    try await provider.markRead(peer: peer, ids: ids)
                    committed = ids
                }
            } catch { return } // leave unconfirmed rows eligible on the next visible snapshot
            return
        }
        guard decryptionAllowed, UIApplication.shared.applicationState == .active else { return }
        let expected = identity?.id
        let ids = (messageByPeer[peer] ?? []).filter {
            visibleIDs.contains($0.id) && $0.recipient_id == expected && $0.verified &&
            $0.read_at == nil && !acknowledgedRead.contains($0.id) && !pendingRead.contains($0.id)
        }.map(\.id)
        guard !ids.isEmpty else { return }
        pendingRead.formUnion(ids)
        let saved = await acknowledge(peer: peer, delivered: ids, read: ids)
        guard identity?.id == expected else { return }
        pendingRead.subtract(ids)
        if saved { acknowledgedRead.formUnion(ids) }
    }

    func conversationAction(peer: String, action: String) async {
        let expected = identity?.id
        do {
            struct Payload: Encodable { let peer_id: String; let action: String }
            let _: SpyderChatKeysAck = try await perform("/v3/conversations/action", method: "POST",
                payload: JSONEncoder().encode(Payload(peer_id: peer, action: action)))
            guard identity?.id == expected else { return }
            if action == "delete" { messageByPeer[peer] = nil; encryptedCache[peer] = nil; conversationPreviews[peer] = nil }
            await loadConversationSummaries()
        } catch { errorMessage = error.localizedDescription }
    }

    func updatePresence(active: Bool) async {
        if SpyderMessengerCutoverPolicy.candidate {
            guard candidateCurrent(cacheEpoch, activePersonaID), !Task.isCancelled else { return }
            try? await SpyderMessengerCandidateRegistry.require().presence(active: active); return
        }
        guard hasIdentity else { return }
        struct Payload: Encodable { let active: Bool }
        let _: SpyderChatKeysAck? = try? await perform("/v3/presence", method: "POST",
            payload: JSONEncoder().encode(Payload(active: active)))
    }

    func updateTyping(peer: String, active: Bool, requiredEpoch: Int? = nil) async {
        if SpyderMessengerCutoverPolicy.candidate {
            guard requiredEpoch == cacheEpoch, candidateCurrent(cacheEpoch, activePersonaID), !Task.isCancelled else { return }
            try? await SpyderMessengerCandidateRegistry.require().typing(peer: peer, active: active); return
        }
        guard hasIdentity else { return }
        struct Payload: Encodable { let peer_id: String; let active: Bool }
        let _: SpyderChatKeysAck? = try? await perform("/v3/typing", method: "POST",
            payload: JSONEncoder().encode(Payload(peer_id: peer, active: active)))
    }

    /// A scoped store keeps chat selection separate from the home carousel and wallet.
    func selectChatPersona(_ id: String, peer: WalletContact) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate { return activePersonaID == id }
        guard !id.isEmpty, personaIDs.contains(id) else { return false }
        if id == activePersonaID { return true }
        let candidate = SpyderChatStore(personaID: id, persistsSelection: false)
        candidate.clearDecryptedCache()
        guard SpyderChatEndpoint.normalized(candidate.serverAddress) == SpyderChatEndpoint.normalized(serverAddress) else {
            errorMessage = "Эти личности подключены к разным серверам. Нельзя автоматически связать их переписки."
            return false
        }
        await candidate.refresh()
        if !candidate.contacts.contains(where: { $0.id == peer.id }), !peer.handle.isEmpty {
            _ = await candidate.inviteUsername(peer.handle)
        }
        guard candidate.activePersonaID == id, candidate.contacts.contains(where: { $0.id == peer.id }) else {
            errorMessage = "Сначала подключи этот контакт от выбранной личности через «Пригласить». У каждой личности отдельные ключи и история."
            return false
        }
        await activatePersona(id)
        guard activePersonaID == id else { return false }
        if let owner = conversationOwnerID {
            UserDefaults.standard.set(id, forKey: Self.chatPersonaKey(owner: owner, peer: peer.id))
        }
        return true
    }

    func sendNextMessage(to peer: String, text: String, personaID: String) async -> Bool {
        if SpyderMessengerCutoverPolicy.candidate { guard activePersonaID == personaID else { return false }; return await sendMessage(to: peer, text: text) }
        guard personaIDs.contains(personaID) else { return false }
        let scoped = SpyderChatStore(personaID: personaID, persistsSelection: false)
        guard scoped.activePersonaID == personaID else { return false }
        // One-off sending signs as this identity without loading its other plaintext conversations.
        scoped.clearDecryptedCache()
        defer { scoped.clearDecryptedCache() }
        guard SpyderChatEndpoint.normalized(scoped.serverAddress) == SpyderChatEndpoint.normalized(serverAddress) else {
            errorMessage = "Эти личности подключены к разным серверам. Отправка остановлена."
            return false
        }
        await scoped.refresh()
        if !scoped.contacts.contains(where: { $0.id == peer }),
           let username = contacts.first(where: { $0.id == peer })?.username {
            _ = await scoped.inviteUsername(username)
        }
        guard scoped.contacts.contains(where: { $0.id == peer }) else {
            errorMessage = "Этот контакт ещё не подключён к выбранной личности. Подключи его через «Пригласить»."
            return false
        }
        let result = await scoped.sendMessage(to: peer, text: text)
        if !result { errorMessage = scoped.errorMessage }
        scoped.clearDecryptedCache()
        return result
    }

    static func chatPersonaKey(owner: String, peer: String) -> String {
        "spyder.chat.conversation.persona.v1." + owner + "." + peer
    }

    func loadOlderNative(peer: String) async {
        let epoch = cacheEpoch, owner = activePersonaID
        guard candidateCurrent(epoch, owner), let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { return }
        do { try native.expandHistory(peer: peer); await loadMessages(peer: peer) }
        catch { if candidateCurrent(epoch, owner) { errorMessage = error.localizedDescription } }
    }
    /// Return verified hits incrementally, scoped to the caller's visible
    /// filter. A failed journal is not a successful search with zero matches.
    func searchNativeHistory(_ term: String, peers: [String], requiredEpoch: Int,
                             publish: @MainActor ([String: [SpyderServerMessage]]) -> Void) async -> Bool {
        let owner = activePersonaID
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2, let native = SpyderMessengerCandidateRegistry.provider else { return false }
        func current() -> Bool {
            !Task.isCancelled && candidateCurrent(requiredEpoch, owner) && SpyderMessengerCandidateRegistry.provider === native
        }
        guard current() else { return false }
        let known = Set(contacts.map(\.id))
        var batch: [String: [SpyderServerMessage]] = [:]
        var complete = true
        var published = false
        for id in peers where known.contains(id) {
            guard current() else { return false }
            guard nativeChatState[id]?.privacy?.blocked == false else { continue }
            do {
                let matches: [SpyderServerMessage]
                if let provider = native as? SpyderNativeWalletBackend {
                    matches = try await provider.recentMatches(peer: id, term: clean)
                } else {
                    let history = try await native.history(peer: id)
                    matches = Array(history.filter { $0.text.localizedCaseInsensitiveContains(clean) }.suffix(20).reversed())
                }
                guard current() else { return false }
                guard nativeChatState[id]?.privacy?.blocked == false else { continue }
                let valid = matches.filter { $0.verified && (($0.sender_id == id && $0.recipient_id == owner) || ($0.sender_id == owner && $0.recipient_id == id)) }
                if !valid.isEmpty { batch[id] = valid }
                if !batch.isEmpty && (!published || batch.count >= 4) {
                    publish(batch)
                    batch.removeAll(keepingCapacity: true)
                    published = true
                }
            } catch is CancellationError { return false }
            catch { complete = false }
        }
        guard current() else { return false }
        if !batch.isEmpty { publish(batch) }
        return complete
    }
    func refreshNativeState(peer: String) async {
        let epoch = cacheEpoch, owner = activePersonaID
        guard candidateCurrent(epoch, owner), !nativeStateBusy.contains(peer), let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { return }
        nativeStateBusy.insert(peer)
        defer { if epoch == cacheEpoch { nativeStateBusy.remove(peer) } }
        do {
            let state = try await native.localState(peer: peer)
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return }
            if nativeChatState[peer] != state { nativeChatState[peer] = state }
        } catch { if candidateCurrent(epoch, owner), !Task.isCancelled { errorMessage = error.localizedDescription } }
    }
    func waitNativeState(peer: String, epoch: Int) async -> Bool {
        let owner = activePersonaID
        while nativeStateBusy.contains(peer) {
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
        }
        return candidateCurrent(epoch, owner) && !Task.isCancelled
    }
    @discardableResult func changeNativeState(peer: String, change: SpyderNativeWalletBackend.LocalChange, requiredEpoch: Int? = nil) async -> Bool {
        let epoch = cacheEpoch, owner = activePersonaID
        guard candidateCurrent(epoch, owner), requiredEpoch == nil || requiredEpoch == epoch, !Task.isCancelled,
              let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { return false }
        let draftTicket: UUID?
        if case .draft = change { draftTicket = nativeLoads.begin(.draft(peer)) } else { draftTicket = nil }
        func applicable() -> Bool {
            candidateCurrent(epoch, owner) && !Task.isCancelled &&
                (draftTicket.map { nativeLoads.owns($0, .draft(peer)) } ?? true)
        }
        while nativeStateBusy.contains(peer) {
            guard applicable() else { return false }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
        }
        guard applicable() else { return false }
        nativeStateBusy.insert(peer)
        defer { if epoch == cacheEpoch { nativeStateBusy.remove(peer) } }
        do {
            let state = try await native.changeLocal(peer: peer, change: change)
            guard applicable() else { return false }
            nativeChatState[peer] = state; return true
        } catch { if applicable() { errorMessage = error.localizedDescription }; return false }
    }
    enum NativeAction { case edit(String, UInt64, String), reaction(String?, UInt64, String), hide }
    @discardableResult func nativeAction(peer: String, message: SpyderServerMessage, action: NativeAction, requiredEpoch: Int) async -> Bool {
        let epoch = cacheEpoch, owner = activePersonaID
        guard requiredEpoch == epoch, candidateCurrent(epoch, owner), !Task.isCancelled, message.verified,
              messageByPeer[peer]?.contains(where: { $0.id == message.id && $0.verified && $0.sender_id == message.sender_id }) == true, !nativeActionBusy.contains(peer),
              let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { return false }
        nativeActionBusy.insert(peer)
        defer { if candidateCurrent(epoch, owner) { nativeActionBusy.remove(peer) } }
        do {
            switch action {
            case .edit(let text, let revision, let clientID):
                guard isOutgoing(message), message.hasAttachment != true,
                      let current = messageByPeer[peer]?.first(where: { $0.id == message.id }),
                      (current.editRevision ?? 0) == (message.editRevision ?? 0) else {
                    errorMessage = "Сообщение изменилось. Откройте редактирование снова."; return false
                }
                try await native.editMessage(peer: peer, target: message.id, text: text, revision: revision, clientID: clientID)
            case .reaction(let emoji, let revision, let clientID):
                guard let current = messageByPeer[peer]?.first(where: { $0.id == message.id }),
                      (current.localReactionRevision ?? 0) == (message.localReactionRevision ?? 0) else { return false }
                try await native.reactMessage(peer: peer, target: message.id, emoji: emoji, revision: revision, clientID: clientID)
            case .hide: try await native.hideMessage(peer: peer, id: message.id)
            }
            guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }
            await loadMessages(peer: peer); await refreshNativeState(peer: peer); await loadConversationSummaries()
            return candidateCurrent(epoch, owner) && !Task.isCancelled
        } catch { if candidateCurrent(epoch, owner), !Task.isCancelled { errorMessage = error.localizedDescription }; return false }
    }
    func isOutgoing(_ message: SpyderServerMessage) -> Bool { message.sender_id == (SpyderMessengerCutoverPolicy.candidate ? activePersonaID : identity?.id) }

    private func candidateCurrent(_ epoch: Int, _ owner: String?) -> Bool {
        candidateAuthorization?() == true && candidateLease.ownsIdentity(owner) && SpyderMessengerCandidateRegistry.provider != nil && SpyderMessengerCutoverPolicy.sameContext(epoch: epoch, current: cacheEpoch, owner: owner, active: activePersonaID, unlocked: decryptionAllowed)
    }
    var usesCandidateEvents: Bool { SpyderMessengerCutoverPolicy.candidate }
    func candidateChanges() -> AsyncStream<Void> {
        guard candidateCurrent(cacheEpoch, activePersonaID), let backend = try? SpyderMessengerCandidateRegistry.require() else { return AsyncStream { $0.finish() } }
        return backend.changes()
    }
    func updateNetworkPath(offline: Bool, for ticket: SpyderIdentitySessionTicket) {
        guard !Task.isCancelled, candidateLease.ticket == ticket else { return }
        if pathUnavailable != offline {
            pathUnavailable = offline
            schedulePushMaintenance()
        }
        if offline { cancelNetworkRecovery() }
        (SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend)?.updateNetworkPath(offline: offline)
    }
    func cancelNetworkRecovery() {
        recovery.cancel()
        pushRecovery.cancel()
        mailboxRecovery.cancel()
    }

    // A generic alert gives permission to check nothing by itself. Defer
    // until the current identity has a verified session, consent and a path.
    func consumeMailboxWake(for ticket: SpyderIdentitySessionTicket) {
        guard !Task.isCancelled, !pathUnavailable, isCandidateReady(for: ticket),
              let provider = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend,
              SpyderInboxWake.pending.takeWake(ready: canOpenNotification(ticket)) else { return }
        mailboxRecovery.submit { [weak self, weak provider] in
            guard let self, let provider, self.canRecover(provider, for: ticket),
                  self.canOpenNotification(ticket) else { return }
            // On failure normal authenticated fetches still run. Never turn
            // a generic push into a send retry, read receipt or direct dial.
            try? await provider.wakeMailbox()
        }
    }
    private func canRecover(_ provider: SpyderNativeWalletBackend, for ticket: SpyderIdentitySessionTicket) -> Bool {
        !Task.isCancelled && !pathUnavailable && isCandidateReady(for: ticket) &&
        SpyderMessengerCandidateRegistry.provider === provider
    }
    /// Manual retry from the inbox. If offline, restart the existing foreground
    /// observation and wait for a real path instead of guessing connectivity.
    func recoverConnection(for ticket: SpyderIdentitySessionTicket) async {
        guard !Task.isCancelled, isCandidateReady(for: ticket) else { return }
        if pathUnavailable { pathCheck = UUID(); return }
        requestNetworkRecovery(for: ticket)
    }
    func requestNetworkRecovery(for ticket: SpyderIdentitySessionTicket, syncPush: Bool = false) {
        guard !Task.isCancelled, !pathUnavailable, candidateLease.ticket == ticket else { return }
        guard isCandidateReady(for: ticket) else { requestCandidateRestart(); return }
        guard let provider = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend else { return }
        recovery.submit { [weak self, weak provider] in
            guard let self, let provider, self.canRecover(provider, for: ticket) else { return }
            let failed: Bool
            do { try await provider.recoverNetwork(); failed = false }
            catch { failed = true }
            guard self.canRecover(provider, for: ticket) else { return }
            if self.recoveryFailed != failed { self.recoveryFailed = failed }
        }
        // APNs registration can take longer than a direct transport handoff.
        // It must never hold the next network_reconnected command in the queue.
        if syncPush {
            pushRecovery.submit { [weak self, weak provider] in
                guard let self, let provider, self.canRecover(provider, for: ticket) else { return }
                await self.syncDelivery()
            }
        }
    }
    private func refreshCandidate() async {
        // Coalesce bursts rather than dropping the last event while a read is in progress.
        if refreshing {
            if !Task.isCancelled { refreshRequested = true }
            return
        }
        let initial = cacheEpoch
        repeat {
            refreshRequested = false
            await refreshCandidateSnapshot()
        } while refreshRequested && cacheEpoch == initial && !Task.isCancelled && !refreshing
    }
    private func refreshCandidateSnapshot() async {
        guard candidateAuthorization?() == true, decryptionAllowed, !refreshing, let expectedOwner = candidateLease.ticket?.identityID,
              candidateLease.ownsIdentity(expectedOwner), let backend = SpyderMessengerCandidateRegistry.provider else { return }
        let token = UUID(); candidateRefreshToken = token; refreshing = true
        defer { if candidateRefreshToken == token { candidateRefreshToken = nil; refreshing = false } }
        let epoch = cacheEpoch
        do {
            let profile = try await backend.profile()
            guard profile.id == expectedOwner else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
            let list = try await backend.contacts()
            guard !Task.isCancelled, decryptionAllowed, epoch == cacheEpoch, candidateRefreshToken == token,
                  candidateAuthorization?() == true, candidateLease.ownsIdentity(expectedOwner), SpyderMessengerCandidateRegistry.provider === backend else { return }
            if activePersonaID != profile.id { activePersonaID = profile.id }
            if personaIDs != [profile.id] { personaIDs = [profile.id] }
            if !hasIdentity { hasIdentity = true }
            if myName != profile.name { myName = profile.name }
            if myUsername != (profile.username ?? "") { myUsername = profile.username ?? "" }
            if contacts != list { contacts = list }
            if myBio != (profile.bio ?? "") { myBio = profile.bio ?? "" }
            if myAvatar != profile.avatar { myAvatar = profile.avatar }
            if !connected { connected = true }
            if !encryptionReady { encryptionReady = true }
            if serverStatus != nil { serverStatus = nil }
            if let native = backend as? SpyderNativeWalletBackend {
                if contactRecovery != native.restorationStatus { contactRecovery = native.restorationStatus }
                await refreshMessageRequests(native, epoch: epoch, owner: expectedOwner)
            }
            guard epoch == cacheEpoch, candidateRefreshToken == token, !Task.isCancelled else { return }
            await loadConversationSummaries()
        } catch {
            guard candidateAuthorization?() == true, epoch == cacheEpoch, candidateRefreshToken == token, !Task.isCancelled else { return }
            connected = false; encryptionReady = false; serverStatus = error.localizedDescription
        }
    }
}
