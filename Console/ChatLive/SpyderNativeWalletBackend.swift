import Foundation

/// The application supplies a real native host, never a legacy HTTP service.
/// Closures must own the same host and close it on cancellation/logout.
struct SpyderNativeCommandChannel: Sendable {
    let command: @Sendable (Data) async throws -> Data
    let close: @Sendable () async -> Void
    /// Synchronously subscribe before taking the initial snapshot. Revisions
    /// only invalidate locally stored data, they never acknowledge delivery.
    let changes: @Sendable () -> AsyncStream<UInt64>
}

/// Public hints from independent untrusted directory mirrors. Rust independently
/// verifies binding and name ownership. Prekeys travel directly between devices.
struct SpyderNativePeerPlan: Sendable {
    let signedBinding: Data
    let addresses: [String]
    // A rejected signed record must not shadow later mirrors.
    let nextMirror: (@Sendable () async throws -> SpyderNativePeerPlan)?
    init(signedBinding: Data, addresses: [String], nextMirror: (@Sendable () async throws -> SpyderNativePeerPlan)? = nil) {
        self.signedBinding = signedBinding; self.addresses = addresses; self.nextMirror = nextMirror
    }
}

/// Local hints only: names and identity IDs are never treated as proof of ownership.
/// Storage is scoped to chain, genesis, owner and device by the Apple adapter.
struct SpyderKnownPeer: Codable, Equatable, Sendable {
    let identity: String
    let name: String
    // 128 maximum-length canonical records fit the existing 16 KiB Keychain item.
    static let limit = 128
    static func decode(_ data: Data, owner: String) throws -> [Self] {
        guard data.count <= 16_384 else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let items = try JSONDecoder().decode([Self].self, from: data)
        guard items.count <= limit, Set(items.map(\.identity)).count == items.count,
              items.allSatisfy({ item in
                  item.identity != owner && item.identity.utf8.count == 64 && !item.identity.allSatisfy({ $0 == "0" }) &&
                  item.identity.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
                  (try? SpyderMessengerCutoverPolicy.name(item.name, prefix: false)) == item.name
              }) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        return items
    }
}
@MainActor struct SpyderKnownPeerStore {
    let load: () throws -> Data?
    let save: (Data) throws -> Void
}

enum SpyderFirstMessageError: Error, Equatable {
    case capacity, identityChanged, invalidRequest, blocked, pendingRequest
}

struct SpyderMessageRequest: Decodable, Identifiable, Equatable, Sendable {
    let identity: String
    let name: String
    let peer: String
    let handle: String
    let active: Bool
    var id: String { handle }
}
enum SpyderRequestDecision: String, Sendable { case accept, decline, block }

@MainActor final class SpyderNativeWalletBackend: SpyderMessengerCandidateBackend {
    typealias PeerDirectory = @MainActor (String, String) async throws -> SpyderNativePeerPlan
    private struct Result<T: Decodable>: Decodable { let ok: Bool; let value: T }
    private struct Empty: Decodable {}
    private struct NameMatch: Decodable {
        struct Record: Decodable { let identity_id: String; let retired_at: UInt64? }
        let name: String; let record: Record
    }
    private struct HistoryPage: Decodable {
        struct Row: Decodable {
            let id: String; let outgoing: Bool; let text: String; let created_ms: UInt64
            let status: Status; let local_read: Bool; let has_attachment: Bool
            let attachment_info: SpyderNativeAttachmentInfo?
            let reply_to: String?; let edit_revision: UInt64?; let local_reaction: String?; let remote_reaction: String?; let local_reaction_revision: UInt64?
        }
        enum Status: String, Decodable { case queued, sent, delivered, read }
        let items: [Row]; let next: UInt64?
    }
    private struct InboxStamp: Decodable {
        let handle: String
        let version: UInt64
        let muted: Bool
        let online: Bool
        let typing: Bool
    }
    private struct Preview {
        let version: UInt64
        let last: SpyderServerMessage?
        let unread: Int
    }
    struct Window: Equatable {
        let handle: String
        let version: UInt64
        let pages: Int
    }
    private var previews: [String: Preview] = [:]
    private struct Commit: Decodable { let id: String; let committed: Bool }
    private struct Contact { let person: SpyderChatPerson; let transport: String; let handle: String }
    private let channel: SpyderNativeCommandChannel
    private let own: SpyderChatPerson
    private let directory: PeerDirectory
    private var peers: [String: Contact] = [:]
    private var historyPages: [String: Int] = [:]
    private var moreHistory: [String: Bool] = [:]
    private var latestWindow: [String: UUID] = [:]
    private let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private var connecting: Set<String> = []
    // Contacts under review cannot be opened, but their endpoint is already
    // reserved while a directory or journal operation yields the main actor.
    private var admitting: [String: Contact] = [:]
    private var routeUpdates: [String: Task<Void, Never>] = [:]
    private let peerStore: SpyderKnownPeerStore?
    private var known: [SpyderKnownPeer] = []
    private var restorationRetryAfter = ContinuousClock.now
    private var restoration: Task<Void, Never>?
    private var restorationDelay: Task<Void, Never>?
    private var restorationWakeRequested = false
    // A missing path suspends automatic work, never access to local chats or drafts.
    private var pathGeneration: UUID? = UUID()
    private static let restorationDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(20)]
    private var closed = false
    private var publication: Task<Void, Never>?
    private var proofLoop: Task<Void, Never>?
    private var renewing: Task<Void, Error>?
    private var proofContext: (sync: SpyderIdentityProofSync, signed: Data)?
    private var renewedAt = ContinuousClock.now
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var watcherTask: Task<Void, Never>?
    #if SPYDER_MESSENGER_V2 && SPYDER_MESSENGER_CALLS
    private var foregroundCalls: SpyderForegroundCalls?
    // One consumer of the native call event stream, tied to this unlock epoch.
    func prepareForegroundCalls(factory: @escaping SpyderForegroundCalls.MediaFactory) throws -> SpyderForegroundCalls {
        try check()
        guard foregroundCalls == nil else { throw SpyderCallBridge.Failure.busy }
        let controller = SpyderForegroundCalls(bridge: SpyderCallBridge(command: channel.command), factory: factory)
        foregroundCalls = controller
        return controller
    }
    func startForegroundCall(identity: String, kind: SpyderCallKind) async throws {
        let c = try contact(identity)
        guard let foregroundCalls else { throw SpyderCallBridge.Failure.unavailable }
        try await foregroundCalls.start(peer: c.transport, kind: kind)
    }
    #endif
    private init(channel: SpyderNativeCommandChannel, own: SpyderChatPerson, peerStore: SpyderKnownPeerStore?, directory: @escaping PeerDirectory) throws {
        self.channel = channel; self.own = own; self.directory = directory; self.peerStore = peerStore
        if let data = try peerStore?.load() { known = try SpyderKnownPeer.decode(data, owner: own.id) }
    }
    private static func hexID(_ value: String) -> Bool {
        value.utf8.count == 64 && !value.allSatisfy({ $0 == "0" }) &&
            value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validEndpoint(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.utf8.allSatisfy { (33...126).contains($0) }
    }
    private func matchesEndpoint(_ identity: String, transport: String, handle: String) -> Bool {
        // Exact same device for an existing identity. Never alias another
        // person's transport or private history, including pending admissions.
        func matches(_ c: Contact) -> Bool {
            if c.person.id == identity { return c.transport == transport && c.handle == handle }
            return c.transport != transport && c.handle != handle
        }
        return peers.values.allSatisfy { matches($0) } && admitting.values.allSatisfy { matches($0) }
    }
    private func reserve(_ contact: Contact) throws {
        try check()
        let id = contact.person.id
        guard connecting.contains(id), matchesEndpoint(id, transport: contact.transport, handle: contact.handle)
        else { throw SpyderFirstMessageError.identityChanged }
        admitting[id] = contact
    }
    private static func object(_ data: Data) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= 128 * 1024,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        return object
    }
    /// Bootstrap inputs must come from trusted enrollment and verified checkpoint
    /// synchronization. This does not generate keys or publish prekey bundles.
    /// On any failure ownership of the channel is relinquished and it is closed.
    static func open(channel: SpyderNativeCommandChannel, name: String, identity: String,
                     evidence: [String], snapshot: String, signedLocal: Data,
                     peerStore: SpyderKnownPeerStore? = nil, directory: @escaping PeerDirectory) async throws -> SpyderNativeWalletBackend {
        do {
            let name = try SpyderMessengerCutoverPolicy.name(name, prefix: false)
            guard hexID(identity) else { throw SpyderMessengerCutoverPolicy.Failure.invalidName }
            let backend = try SpyderNativeWalletBackend(channel: channel, own: person(identity, name), peerStore: peerStore, directory: directory)
            try await backend.ack(["op":"update_chain", "evidence":evidence, "snapshot":snapshot])
            let actual: String = try await backend.call(["op":"resolve", "name":name])
            guard actual == identity else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
            try await backend.ack(["op":"install_local", "identity":identity, "signed":try object(signedLocal)])
            return backend
        } catch { await channel.close(); throw error }
    }
    /// Bootstrap using real read-only proof sources. The signature is created
    /// by the authenticated local device, and Rust verifies consensus enrollment.
    /// No prekey is allocated or published just because the app was opened.
    static func openSynchronized(channel: SpyderNativeCommandChannel, name: String?, identity: String,
                                 sources: [SpyderIdentityProofSource], signedLocal: Data,
                                 signalKey: String, peerStore: SpyderKnownPeerStore? = nil, directory: @escaping PeerDirectory) async throws -> SpyderNativeWalletBackend {
        do {
            guard hexID(identity), !signalKey.isEmpty, signalKey.utf8.count <= 1024,
                  signalKey.utf8.count.isMultiple(of: 2), signalKey.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
            let sync = try SpyderIdentityProofSync(sources: sources, command: channel.command)
            _ = try await sync.synchronize()
            let resolved: String
            if let name { resolved = name } else {
                let payload = try JSONSerialization.data(withJSONObject: ["op":"own_name", "identity":identity])
                let reply = try JSONDecoder().decode(Result<String>.self, from: await channel.command(payload))
                guard reply.ok else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                resolved = reply.value
            }
            let name = try SpyderMessengerCutoverPolicy.name(resolved, prefix: false)
            let backend = try SpyderNativeWalletBackend(channel: channel, own: person(identity, name), peerStore: peerStore, directory: directory)
            let actual: String = try await backend.call(["op":"resolve", "name":name])
            guard actual == identity else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
            try await backend.ack(["op":"install_local", "identity":identity, "signed":try object(signedLocal)])
            try await backend.ack(["op":"prepare_signal", "identity_key":signalKey])
            return backend
        } catch { await channel.close(); throw error }
    }
    /// Registry refuses installation unless the deliberate candidate build flag
    /// is enabled. The caller must recheck wallet ownership after async startup.
    func register(expectedIdentity: String) throws {
        guard !closed, own.id == expectedIdentity else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        try SpyderMessengerCandidateRegistry.install(self)
    }
    private static func person(_ id: String, _ label: String) -> SpyderChatPerson {
        SpyderChatPerson(id: id, name: label, username: label + ".spyder")
    }
    private func check() throws {
        guard !closed, !Task.isCancelled else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
    }
    private func response(_ payload: [String: Any]) async throws -> Data {
        try check()
        let result = try await channel.command(JSONSerialization.data(withJSONObject: payload))
        try check()
        return result
    }
    private func call<T: Decodable>(_ payload: [String: Any]) async throws -> T {
        let response = try JSONDecoder().decode(Result<T>.self, from: await self.response(payload))
        guard response.ok else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        return response.value
    }
    private func ack(_ payload: [String: Any]) async throws {
        let bytes = try await response(payload)
        guard let obj = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], obj["ok"] as? Bool == true,
              obj["value"] is NSNull else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
    }
    func updateNetworkPath(offline: Bool) {
        guard !closed, offline != (pathGeneration == nil) else { return }
        if !offline { pathGeneration = UUID(); return }
        pathGeneration = nil
        restorationDelay?.cancel()
        restorationDelay = nil
        restorationWakeRequested = false
        // The old pass owns its connecting set until its child lookups exit.
        restoration?.cancel()
    }
    func wakeMailbox() async throws {
        try check()
        guard let generation = pathGeneration else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        // Never gate reconnection on the availability of the directory.
        // A stale native proof still rejects traffic independently.
        if proofContext != nil, renewedAt.duration(to: .now) >= .seconds(160) {
            try? await refreshPilotIfDue()
            try check()
            guard generation == pathGeneration else { throw CancellationError() }
        }
        try await ack(["op":"mailbox_wake"])
        try check()
        guard generation == pathGeneration else { throw CancellationError() }
        // Only an authenticated receive in Rust may invalidate the inbox.
    }
    func recoverNetwork() async throws {
        guard let generation = pathGeneration else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        // Never gate reconnection on the availability of the directory.
        // A stale native proof still rejects traffic independently.
        if proofContext != nil, renewedAt.duration(to: .now) >= .seconds(160) {
            try? await refreshPilotIfDue()
            try check()
            guard generation == pathGeneration else { throw CancellationError() }
        }
        try await ack(["op":"network_reconnected"])
        try check()
        guard generation == pathGeneration else { throw CancellationError() }
        retryKnownContacts(immediately: true)
        notify()
    }
    func profile() async throws -> SpyderChatPerson { try check(); return own }
    func contacts() async throws -> [SpyderChatPerson] {
        try check(); startRestoringContacts(); return peers.values.map(\.person).sorted { $0.id < $1.id }
    }
    /// Hints are scoped to the current installation. Only a verified binding
    /// can open the local journal. No prekey requests during bulk restoration.
    enum Restoration: Equatable {
        case complete, loading(Int), partial(Int)
    }
    var restorationStatus: Restoration {
        let count = known.lazy.filter { self.peers[$0.identity] == nil }.count
        guard count > 0 else { return .complete }
        return restoration != nil ? .loading(count) : .partial(count)
    }
    private func startRestoringContacts(attempt: Int = 0) {
        guard !closed, pathGeneration != nil, restoration == nil, restorationDelay == nil,
              ContinuousClock.now >= restorationRetryAfter else { return }
        let hints = known.filter { peers[$0.identity] == nil && !connecting.contains($0.identity) }
        guard !hints.isEmpty else { return }
        restoration = Task { [weak self] in
            defer { self?.finishRestoration(attempt: attempt) }
            // The app can have been locked between persisting a hint and
            // receiving the decision acknowledgement. A still-pending request
            // must remain a request. Check before starting any directory I/O.
            guard let rows = try? await self?.messageRequests() else { return }
            let pending = Set(rows.map(\.identity))
            guard let hints = try? self?.reconcileHints(hints, pending: pending) else { return }
            // Bounded fan-out prevents an unreachable first peer from holding
            // up the entire address book. Refresh the inbox once per batch.
            for start in stride(from: 0, to: hints.count, by: 4) {
                guard let self, !self.closed, !Task.isCancelled else { return }
                do { try await self.restoreBatch(hints[start..<min(start + 4, hints.count)]) }
                catch { return }
                guard !self.closed, !Task.isCancelled else { return }
                self.notify()
            }
        }
        notify()
    }
    private func restoreBatch(_ hints: ArraySlice<SpyderKnownPeer>) async throws {
        let batch = Array(hints).filter { hint in
            known.contains(hint) && peers[hint.identity] == nil && connecting.insert(hint.identity).inserted
        }
        defer {
            for hint in batch {
                connecting.remove(hint.identity)
                admitting.removeValue(forKey: hint.identity)
            }
        }
        let lookups = batch.map { hint in
            Task { @MainActor [weak self] in
                guard let self, !self.closed, !Task.isCancelled else { return }
                do {
                    let owner: String = try await self.call(["op":"resolve", "name":hint.name])
                    guard owner == hint.identity else { return }
                    let route = try await self.installVerifiedRoute(name: hint.name, identity: owner)
                    try self.reserve(route)
                } catch { return } // Keep an unavailable hint eligible for a later retry.
            }
        }
        await withTaskCancellationHandler(operation: {
            for lookup in lookups { await lookup.value }
        }, onCancel: { for lookup in lookups { lookup.cancel() } })
        try check()
        let ready = batch.filter { admitting[$0.identity] != nil }
        guard !ready.isEmpty else { return }
        // A first message may arrive during lookup. Take one fresh snapshot
        // for the batch, then publish without another suspension point.
        let pending = Set(try await messageRequests().map(\.identity))
        for hint in ready { connecting.remove(hint.identity) }
        for hint in try reconcileHints(ready, pending: pending) {
            if let contact = admitting[hint.identity] { peers[hint.identity] = contact }
        }
    }
    private func finishRestoration(attempt: Int) {
        guard !closed else { return }
        restoration = nil
        let wake = restorationWakeRequested
        restorationWakeRequested = false
        guard pathGeneration != nil, !Task.isCancelled || wake,
              known.contains(where: { peers[$0.identity] == nil }) else {
            notify()
            return
        }
        // A reconnect during a failed directory lookup deserves one fresh
        // pass. Do not overlap the old pass or reuse its list of identities.
        if wake {
            restorationRetryAfter = .now
            startRestoringContacts()
            if restoration == nil { notify() }
            return
        }
        if Self.restorationDelays.indices.contains(attempt) {
            let delay = Self.restorationDelays[attempt]
            // A quiet inbox produces no revision to trigger another lookup.
            // Keep a single cancellable timer and never hold the owner asleep.
            restorationDelay = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !self.closed, !Task.isCancelled else { return }
                self.restorationDelay = nil
                self.startRestoringContacts(attempt: attempt + 1)
            }
        } else {
            // Stop automatic retries. Later contact refreshes retain the
            // original cooldown and explicit network wakes can interrupt it.
            restorationRetryAfter = ContinuousClock.now.advanced(by: .seconds(60))
        }
        notify()
    }
    func retryKnownContacts(immediately: Bool = false) {
        guard !closed, pathGeneration != nil, !Task.isCancelled else { return }
        if immediately {
            if restoration != nil {
                restorationWakeRequested = true
                return
            }
            restorationDelay?.cancel()
            restorationDelay = nil
            restorationRetryAfter = .now
        }
        startRestoringContacts()
    }
    private func reconcileHints(_ hints: [SpyderKnownPeer], pending: Set<String>) throws -> [SpyderKnownPeer] {
        try check()
        let unconfirmed = pending.filter { peers[$0] == nil && !connecting.contains($0) }
        if !unconfirmed.isEmpty, let peerStore {
            let next = known.filter { !unconfirmed.contains($0.identity) }
            if next != known {
                try peerStore.save(JSONEncoder().encode(next))
                known = next
            }
        }
        return hints.filter { !pending.contains($0.identity) && known.contains($0) }
    }
    private func remember(identity: String, name: String) throws {
        guard let peerStore else { return }
        var next = known
        let hint = SpyderKnownPeer(identity: identity, name: name)
        if let index = next.firstIndex(where: { $0.identity == identity }) { next[index] = hint }
        else {
            guard next.count < SpyderKnownPeer.limit else { throw SpyderFirstMessageError.capacity }
            next.append(hint)
        }
        let bytes = try JSONEncoder().encode(next)
        _ = try SpyderKnownPeer.decode(bytes, owner: own.id)
        if next != known { try peerStore.save(bytes); known = next }
    }
    func search(prefix: String) async throws -> [SpyderChatPerson] {
        let prefix = try SpyderMessengerCutoverPolicy.name(prefix, prefix: true)
        let matches: [NameMatch] = try await call(["op":"search", "prefix":prefix, "limit":50])
        var seen: Set<String> = []
        return try matches.prefix(50).compactMap { match in
            let name = try SpyderMessengerCutoverPolicy.name(match.name, prefix: false)
            guard name.hasPrefix(prefix), match.record.retired_at == nil, Self.hexID(match.record.identity_id),
                  match.record.identity_id != own.id, seen.insert(match.record.identity_id).inserted else { return nil }
            return Self.person(match.record.identity_id, name)
        }
    }
    func connect(name input: String, expectedIdentity: String?) async throws -> SpyderChatPerson {
        let person = try await prepareConversation(name: input, expectedIdentity: expectedIdentity)
        try await establishSession(peer: person.id)
        return person
    }
    func prepareConversation(name input: String, expectedIdentity: String?, reviewingBlocked: Bool = false) async throws -> SpyderChatPerson {
        let name = try SpyderMessengerCutoverPolicy.name(input, prefix: false)
        let identity: String = try await call(["op":"resolve", "name":name])
        guard Self.hexID(identity), identity != own.id, expectedIdentity == nil || expectedIdentity == identity else {
            throw SpyderFirstMessageError.identityChanged
        }
        if !known.contains(where: { $0.identity == identity }), known.count >= SpyderKnownPeer.limit {
            throw SpyderFirstMessageError.capacity
        }
        // An explicit open can join an in-progress restore of the same ID.
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while connecting.contains(identity) {
            try check()
            guard ContinuousClock.now < deadline else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(40))
        }
        try check()
        if let existing = peers[identity], existing.person.name == name {
            let handle: String = try await call(["op":"conversation", "peer":existing.transport])
            guard existing.handle == handle else { throw SpyderFirstMessageError.identityChanged }
            try await checkConversationAccess(handle: handle, reviewingBlocked: reviewingBlocked)
            return existing.person
        }
        guard connecting.insert(identity).inserted else { throw SpyderFirstMessageError.identityChanged }
        defer { connecting.remove(identity); admitting.removeValue(forKey: identity) }
        if try await messageRequests().contains(where: { $0.identity == identity }) {
            notify()
            throw SpyderFirstMessageError.pendingRequest
        }
        let route = try await installVerifiedRoute(name: name, identity: identity)
        try reserve(route)
        try await checkConversationAccess(handle: route.handle, reviewingBlocked: reviewingBlocked)
        // A first message may have arrived during directory I/O.
        if try await messageRequests().contains(where: { $0.identity == identity }) {
            notify()
            throw SpyderFirstMessageError.pendingRequest
        }
        try check()
        try remember(identity: identity, name: name)
        peers[identity] = route
        notify()
        return route.person
    }

    private func checkConversationAccess(handle: String, reviewingBlocked: Bool) async throws {
        let state: LocalState = try await call(["op":"local_chat_state", "handle":handle])
        guard let privacy = state.privacy else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        guard !privacy.blocked || reviewingBlocked else { throw SpyderFirstMessageError.blocked }
    }

    private func installVerifiedRoute(name: String, identity: String, expected: SpyderMessageRequest? = nil) async throws -> Contact {
        try check()
        var plan = try await directory(name, identity)
        var verifiedTransport: String?
        for attempt in 0..<8 {
            try check()
            guard plan.addresses.count <= 16, plan.addresses.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            let reply = try await response(["op":"install_peer", "name":name, "identity":identity, "signed":try Self.object(plan.signedBinding)])
            // Retry only an explicit native rejection, not ambiguous I/O failure.
            if let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
               object["ok"] as? Bool == false, object["error"] as? String == "command rejected", object["value"] == nil {
                guard attempt < 7, let next = plan.nextMirror else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                plan = try await next()
                continue
            }
            let accepted = try JSONDecoder().decode(Result<String>.self, from: reply)
            guard accepted.ok else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            verifiedTransport = accepted.value; break
        }
        guard let transport = verifiedTransport, Self.validEndpoint(transport, limit: 128) else {
            throw SpyderFirstMessageError.identityChanged
        }
        let handle: String = try await call(["op":"conversation", "peer":transport])
        guard Self.validEndpoint(handle, limit: 256),
              matchesEndpoint(identity, transport: transport, handle: handle),
              expected.map({ $0.identity == identity && $0.name == name && $0.peer == transport && $0.handle == handle }) ?? true
        else { throw SpyderFirstMessageError.identityChanged }
        // Install no address hints from a directory record linked to another
        // transport or history, including a refresh of an inactive request.
        for address in plan.addresses {
            try check()
            _ = try? await ack(["op":"address", "peer":transport, "address":address])
        }
        try check()
        return Contact(person: Self.person(identity, name), transport: transport, handle: handle)
    }
    /// A verified local conversation handle is enough for history and drafts.
    /// Sending still requires an authenticated session with this exact device.
    func establishSession(peer: String) async throws {
        let person = try contact(peer)
        let localName = try SpyderMessengerCutoverPolicy.name(own.username ?? "", prefix: false)
        let state = try await localState(peer: peer)
        guard state.privacy?.blocked == false else { throw SpyderFirstMessageError.blocked }
        try await SpyderPrekeyWait.untilReady {
            let current = try self.contact(peer)
            guard current.handle == person.handle, current.transport == person.transport else {
                throw SpyderFirstMessageError.identityChanged
            }
            return try await self.call(["op":"ensure_session", "peer":person.transport, "local_name":localName])
        }
        let current: String = try await call(["op":"conversation", "peer":person.transport])
        guard current == person.handle, try contact(peer).handle == current else { throw SpyderFirstMessageError.identityChanged }
    }

    func messageRequests() async throws -> [SpyderMessageRequest] {
        let rows: [SpyderMessageRequest] = try await call(["op":"message_requests", "known":Array(peers.keys).sorted()])
        guard rows.count <= 128, Set(rows.map(\.handle)).count == rows.count,
              Set(rows.map(\.peer)).count == rows.count,
              Set(rows.map(\.identity)).count == rows.count else {
            throw SpyderFirstMessageError.invalidRequest
        }
        var result: [SpyderMessageRequest] = []
        for row in rows {
            guard row.identity != own.id, Self.hexID(row.identity),
                  try SpyderMessengerCutoverPolicy.name(row.name, prefix: false) == row.name,
                  Self.validEndpoint(row.peer, limit: 128), Self.validEndpoint(row.handle, limit: 256),
                  matchesEndpoint(row.identity, transport: row.peer, handle: row.handle)
            else { throw SpyderFirstMessageError.invalidRequest }
            if peers[row.identity] == nil { result.append(row) }
        }
        return result
    }

    /// Peer-supplied URLs and attachments remain inert. No receipt command,
    /// remote fetch or automatic acceptance is part of this local lookup.
    func requestPreview(_ request: SpyderMessageRequest) async throws -> (String, Bool) {
        guard try await messageRequests().contains(request), !connecting.contains(request.identity)
        else { throw SpyderFirstMessageError.invalidRequest }
        let page: HistoryPage = try await call(["op":"history_local", "handle":request.handle, "limit":1])
        guard page.items.count == 1, let row = page.items.first, !row.outgoing,
              row.text.utf8.count <= 16 * 1024, try await messageRequests().contains(request),
              !connecting.contains(request.identity), peers[request.identity] == nil else {
            throw SpyderFirstMessageError.invalidRequest
        }
        return (String(row.text.prefix(500)), row.has_attachment)
    }

    /// Never open, acknowledge or reveal an unsolicited chat on listing.
    /// Resolve only a currently present, verified request. The Rust journal
    /// owns the actual decision and checks the peer and handle atomically.
    func decide(_ request: SpyderMessageRequest, decision: SpyderRequestDecision) async throws -> SpyderChatPerson? {
        guard let current = try await messageRequests().first(where: { $0.handle == request.handle }),
              current.identity == request.identity, current.peer == request.peer, current.name == request.name,
              !connecting.contains(request.identity) else { throw SpyderFirstMessageError.invalidRequest }
        let id = current.identity
        guard connecting.insert(id).inserted else { throw SpyderFirstMessageError.identityChanged }
        defer { connecting.remove(id); admitting.removeValue(forKey: id) }
        let command: [String:Any] = ["op":"resolve_request", "peer":current.peer, "handle":current.handle, "decision":decision.rawValue]
        guard decision == .accept else {
            try await ack(command)
            notify()
            return nil
        }
        if !known.contains(where: { $0.identity == id }), known.count >= SpyderKnownPeer.limit {
            throw SpyderFirstMessageError.capacity
        }
        let resolved: String = try await call(["op":"resolve","name":current.name])
        guard resolved == id else { throw SpyderFirstMessageError.identityChanged }
        if !current.active {
            _ = try await installVerifiedRoute(name: current.name, identity: id, expected: current)
        }
        let handle: String = try await call(["op":"conversation", "peer":current.peer])
        guard handle == current.handle, peers[id] == nil else { throw SpyderFirstMessageError.identityChanged }
        let route = Contact(person: Self.person(id, current.name), transport: current.peer, handle: handle)
        try reserve(route)
        let state: LocalState = try await call(["op":"local_chat_state", "handle":handle])
        guard state.privacy?.blocked == false else { throw SpyderFirstMessageError.blocked }
        // The binding can become active during a refresh, but the request
        // selected by the user must still be present with the same endpoint.
        guard try await messageRequests().contains(where: {
            $0.identity == id && $0.peer == current.peer && $0.handle == handle && $0.name == current.name
        }) else { throw SpyderFirstMessageError.invalidRequest }
        try check()
        // Persist a restorable hint before consuming the durable request.
        // A storage failure must leave the incoming chat in the requests list.
        let oldHint = known.first { $0.identity == id }
        try remember(identity: id, name: current.name)
        do {
            do { try await ack(command) }
            catch {
                try check()
                // The command is idempotent, including a lost first reply.
                try await ack(command)
            }
        } catch {
            // A lost response does not prove rejection. Only roll back
            // when the same request is demonstrably still pending. On
            // cancellation, restore reconciles the hint with the journal.
            if let peerStore, let fresh = try? await messageRequests(), !closed,
               fresh.contains(where: { $0.handle == current.handle && $0.peer == current.peer && $0.identity == id }) {
                var next = known.filter { $0.identity != id }
                if let oldHint { next.append(oldHint) }
                try peerStore.save(JSONEncoder().encode(next))
                known = next
            }
            notify()
            throw error
        }
        try check()
        peers[id] = route
        if current.active {
            // A restored Signal session may no longer have a live QUIC route.
            // Never wait for discovery on the way to the composer. The host
            // verifies the same peer before it may take any new addresses.
            routeUpdates[id] = Task { [weak self] in
                guard let self, !self.closed, !Task.isCancelled else { return }
                defer { self.routeUpdates[id] = nil }
                _ = try? await self.installVerifiedRoute(name: current.name, identity: id)
            }
        }
        notify()
        return route.person
    }

    private func contact(_ peer: String) throws -> Contact {
        try check(); guard let c = peers[peer] else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }; return c
    }
    /// Trusted local provisioning only. Never pass a public directory response here.
    /// Rust validates exact peer, node pins and capabilities, and seals the plan in SQLite.
    func importMailboxPlan(_ data: Data, for peer: String) async throws {
        let c = try contact(peer)
        guard data.count <= 32_768, let plan = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              plan["peer"] as? String == c.transport else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        try await ack(["op":"import_mailbox_plan", "plan":plan])
    }
    private func rows(_ peer: String, pages: Int, trackMore: Bool = false,
                      stopAfterFinding ids: Set<String>? = nil) async throws -> [HistoryPage.Row] {
        let c = try contact(peer)
        let window = trackMore ? UUID() : nil
        if let window { latestWindow[peer] = window }
        var before: UInt64?; var result: [HistoryPage.Row] = []; var seen: Set<String> = []; var hasMore = false
        for _ in 0..<pages {
            var payload: [String: Any] = ["op":"history_local", "handle":c.handle, "limit":32]
            if let before { payload["before"] = before }
            let page: HistoryPage = try await call(payload)
            if let window, latestWindow[peer] != window { throw CancellationError() }
            guard page.items.count <= 32 else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            for row in page.items where seen.insert(row.id).inserted { result.append(row) }
            hasMore = page.next != nil
            guard let next = page.next else { break }
            guard next > 0, before.map({ next < $0 }) ?? true else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            if let ids, ids.isSubset(of: seen) { break }
            before = next
        }
        if trackMore { moreHistory[peer] = hasMore }
        return result
    }
    private func model(_ row: HistoryPage.Row, peer: String) -> SpyderServerMessage {
        let date = timestamp.string(from: Date(timeIntervalSince1970: Double(row.created_ms) / 1000))
        // Receipt timestamps are not exposed by the current journal ABI. Empty
        // strings indicate presence of a receipt only; never invent a timestamp.
        let delivered = row.outgoing && (row.status == .delivered || row.status == .read)
        let read = row.outgoing ? row.status == .read : row.local_read
        return SpyderServerMessage(id: row.id, client_id: row.id, sender_id: row.outgoing ? own.id : peer,
            recipient_id: row.outgoing ? peer : own.id, text: row.has_attachment && row.text.isEmpty ? (row.attachment_info.flatMap { $0.valid ? $0.filename : nil } ?? "Вложение недоступно") : row.text,
            created_at: date, delivered_at: delivered ? "" : nil, read_at: read ? "" : nil, verified: true,
            queued: row.outgoing && row.status == .queued, replyTo: row.reply_to, editRevision: row.edit_revision,
            localReaction: row.local_reaction, remoteReaction: row.remote_reaction, localReactionRevision: row.local_reaction_revision, hasAttachment: row.has_attachment, nativeAttachment: row.has_attachment ? row.attachment_info.flatMap { $0.valid ? $0 : nil } : nil)
    }
    func history(peer: String) async throws -> [SpyderServerMessage] {
        try await rows(peer, pages: historyPages[peer] ?? 8, trackMore: true).reversed().map { model($0, peer: peer) }
    }
    // The global search must not take ownership of an open conversation's cursor.
    func recentMatches(peer: String, term: String) async throws -> [SpyderServerMessage] {
        let page = try await rows(peer, pages: historyPages[peer] ?? 8)
        var matches: [SpyderServerMessage] = []
        for row in page {
            if !row.has_attachment && !row.text.localizedCaseInsensitiveContains(term) { continue }
            let item = model(row, peer: peer)
            guard item.text.localizedCaseInsensitiveContains(term) else { continue }
            matches.append(item)
            if matches.count == 20 { break }
        }
        return matches
    }
    func canLoadOlder(peer: String) -> Bool { moreHistory[peer] == true && (historyPages[peer] ?? 8) < 64 }
    func expandHistory(peer: String) throws {
        _ = try contact(peer); guard canLoadOlder(peer: peer) else { return }
        historyPages[peer] = min(64, (historyPages[peer] ?? 8) + 8)
    }
    // One local metadata query per group, no message bodies, links or
    // credentials. A stamp is valid only for this host and this exact route.
    private func inboxStamps(_ routes: [Contact]) async throws -> [InboxStamp] {
        guard !routes.isEmpty else { return [] }
        let targets = routes.map { ["peer":$0.transport, "handle":$0.handle] }
        let stamps: [InboxStamp] = try await call(["op":"inbox_stamps", "targets":targets])
        guard stamps.count == routes.count else { throw SpyderFirstMessageError.identityChanged }
        for (stamp, route) in zip(stamps, routes) {
            let current = try contact(route.person.id)
            guard stamp.handle == route.handle, current.handle == route.handle, current.transport == route.transport
            else { throw SpyderFirstMessageError.identityChanged }
        }
        return stamps
    }

    func window(peer: String) async throws -> Window {
        let route = try contact(peer)
        let pages = historyPages[peer] ?? 8
        guard let stamp = try await inboxStamps([route]).first else { throw SpyderFirstMessageError.identityChanged }
        return Window(handle: stamp.handle, version: stamp.version, pages: pages)
    }

    func conversations() async throws -> [SpyderConversationSummary] {
        let people = try await contacts()
        var output: [SpyderConversationSummary] = []
        // Allow time-sensitive composer and transport work between groups.
        for start in stride(from: 0, to: people.count, by: 32) {
            let routes = try people[start..<min(people.count, start + 32)].map { try contact($0.id) }
            let stamps = try await inboxStamps(routes)
            for (route, stamp) in zip(routes, stamps) {
                let person = route.person
                let preview: Preview
                if let cached = previews[route.handle], cached.version == stamp.version {
                    preview = cached
                } else {
                    let history = try await rows(person.id, pages: 8)
                    guard try contact(person.id).handle == route.handle else { throw SpyderFirstMessageError.identityChanged }
                    preview = Preview(version: stamp.version, last: history.first.map { model($0, peer: person.id) },
                                      unread: history.lazy.filter { !$0.outgoing && !$0.local_read }.count)
                    if (previews[route.handle]?.version ?? 0) <= stamp.version { previews[route.handle] = preview }
                }
                // Activity and mute state always come from the current privacy
                // check, never from a cached preview.
                output.append(SpyderConversationSummary(peer: person, preferences: .init(muted: stamp.muted, hidden: false),
                    last_message: nil, unread_count: preview.unread, online: stamp.online, typing: stamp.typing,
                    nativeLastMessage: preview.last))
            }
        }
        return output
    }
    func send(peer: String, text: String, clientID: String) async throws {
        let c = try contact(peer)
        let commit: Commit = try await call(["op":"send", "peer":c.transport, "text":text, "client_id":clientID, "keep_draft":true])
        guard commit.committed, !commit.id.isEmpty else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        notify()
    }
    struct ContactPrivacy: Decodable, Equatable {
        let blocked: Bool; let muted: Bool; let share_read: Bool; let share_activity: Bool
    }
    struct LocalState: Decodable, Equatable {
        let privacy: ContactPrivacy?
        let favorite_contact: Bool?; let hidden_contact: Bool?; let pinned: Bool; let archived: Bool; let pinned_message: String?; let draft: String; let draft_reply: String?
        let draft_client_id: String?

        func retryID(text: String, reply: String?) -> String? {
            guard draft_reply == reply, draft.utf8.elementsEqual(text.utf8) else { return nil }
            return draft_client_id
        }

    }
    enum LocalChange {
        case blockContact(Bool), shareRead(Bool), shareActivity(Bool), favoriteContact(Bool), hideContact(Bool), pin(Bool), archive(Bool), pinMessage(String?), draft(String, String?)
        var payload: [String: Any] {
            switch self {
            case .blockContact(let value): return ["kind":"block_contact", "value":value]
            case .shareRead(let value): return ["kind":"share_read", "value":value]
            case .shareActivity(let value): return ["kind":"share_activity", "value":value]
            case .hideContact(let value): return ["kind":"hide_contact", "value":value]
            case .favoriteContact(let value): return ["kind":"favorite_contact", "value":value]
            case .pin(let value): return ["kind":"pin", "value":value]
            case .archive(let value): return ["kind":"archive", "value":value]
            case .pinMessage(let id): return ["kind":"pin_message", "id":id.map { $0 as Any } ?? NSNull()]
            case .draft(let text, let reply): return ["kind":"draft", "text":text, "reply":reply.map { $0 as Any } ?? NSNull()]
            }
        }
    }
    func localState(peer: String) async throws -> LocalState {
        try await call(["op":"local_chat_state", "handle":try contact(peer).handle])
    }
    func changeLocal(peer: String, change: LocalChange) async throws -> LocalState {
        let result: LocalState = try await call(["op":"change_local_chat", "handle":try contact(peer).handle, "change":change.payload])
        switch change {
        case .blockContact(let value): guard result.privacy?.blocked == value else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        case .shareRead(let value): guard result.privacy?.share_read == value else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        case .shareActivity(let value): guard result.privacy?.share_activity == value else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        default: break
        }
        if case .draft = change {} else { notify() }; return result
    }
    func hideMessage(peer: String, id: String) async throws {
        try await ack(["op":"hide_message", "handle":try contact(peer).handle, "id":id]); notify()
    }
    func sendReply(peer: String, text: String, reply: String, clientID: String) async throws {
        try await commitAction(["op":"send", "peer":try contact(peer).transport, "text":text, "reply_to":reply, "client_id":clientID, "keep_draft":true])
    }
    private struct ComposerResult: Decodable {
        let handle: String
        let id: String?
        let state: LocalState
    }
    private nonisolated static func isEventID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private nonisolated static func isAttemptID(_ id: String) -> Bool {
        isEventID(id) || UUID(uuidString: id)?.uuidString.lowercased() == id
    }
    private func composerState(route: Contact, text: String, reply: String?, id: String,
                               checkOnly: Bool) async throws -> ComposerResult {
        let result: ComposerResult = try await call([
            "op": "composer_draft", "peer": route.transport, "handle": route.handle, "text": text,
            "reply_to": reply.map { $0 as Any } ?? NSNull(), "client_id": id, "check_only": checkOnly
        ])
        let current = try contact(route.person.id)
        guard result.handle == route.handle, current.handle == route.handle, current.transport == route.transport,
              result.state.privacy?.blocked == false, result.id.map(Self.isEventID) ?? true else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        return result
    }

    /// The native journal keeps an attempt ID with the protected draft until
    /// commit. Reopening a chat restores the attempt, never the authorization
    /// to send it. A failed response is reconciled without a second send.
    func sendComposerDraft(peer: String, text: String, reply: String?, clientID: String,
                           authorized: @MainActor () -> Bool,
                           saved: @MainActor (LocalState) -> Void) async throws -> LocalState? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 2_000, clean.utf8.count <= 10_000,
              Self.isAttemptID(clientID), authorized() else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        let route = try contact(peer)
        let reserved = try await composerState(route: route, text: clean, reply: reply, id: clientID, checkOnly: false)
        guard authorized() else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        if reserved.id != nil {
            notify()
            return reserved.state
        }
        let staged = reserved.state
        guard let attempt = staged.retryID(text: clean, reply: reply), Self.isAttemptID(attempt) else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        saved(staged)
        guard authorized() else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        do {
            let commit: Commit = try await call([
                "op": "send", "peer": route.transport, "composer_handle": route.handle,
                "text": clean, "client_id": attempt, "reply_to": reply.map { $0 as Any } ?? NSNull()
            ])
            guard commit.committed, Self.isEventID(commit.id) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        } catch {
            guard authorized() else { throw error }
            let status = try await composerState(route: route, text: clean, reply: reply, id: attempt, checkOnly: true)
            guard authorized(), status.id != nil else { throw error }
            notify()
            return status.state
        }
        // Commit already cleared this exact attempt atomically. Never follow it
        // with a write that could erase a newer draft in another open view.
        notify()
        guard authorized(), let state = try? await localState(peer: peer), authorized() else { return nil }
        return state
    }
    func editMessage(peer: String, target: String, text: String, revision: UInt64, clientID: String) async throws {
        try await commitAction(["op":"edit_message", "peer":try contact(peer).transport, "target":target, "text":text, "revision":revision, "client_id":clientID])
    }
    func reactMessage(peer: String, target: String, emoji: String?, revision: UInt64, clientID: String) async throws {
        try await commitAction(["op":"react_message", "peer":try contact(peer).transport, "target":target, "emoji":emoji.map { $0 as Any } ?? NSNull(), "revision":revision, "client_id":clientID])
    }
    private func commitAction(_ payload: [String: Any]) async throws {
        let commit: Commit = try await call(payload)
        guard commit.committed, !commit.id.isEmpty else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        notify()
    }
    // Bounded native attachment API. Offline blob caching remains a separate gate.
    // A retry MUST use the same 32-character lowercase client ID and bytes.
    enum AttachmentKind: String, Codable { case photo, video, document, voice }
    struct AttachmentProgress: Decodable { let missing: Int; let pending: Bool }
    private struct AttachmentExport: Decodable { let filename: String; let mime: String; let kind: AttachmentKind; let data_hex: String }
    private struct AttachmentPage: Decodable {
        let filename: String; let mime: String; let kind: AttachmentKind
        let offset: Int; let total: Int; let next: Int?; let data_hex: String
    }
    nonisolated private static let attachmentPageBytes = 1024 * 1024
    // Use a nonisolated async boundary for large hex and JSON conversions.
    // The current task retains cancellation. No key, store or channel crosses it.
    nonisolated static func attachmentRequest(transport: String, clientID: String, kind: String,
                                              filename: String, mime: String, data: Data, caption: String?) async throws -> Data {
        try Task.checkCancellation()
        guard (1...SpyderNativeAttachmentInfo.maxBytes).contains(data.count) else {
            throw SpyderMessengerCutoverPolicy.Failure.unavailable
        }
        let digits = Array("0123456789abcdef".utf8)
        var result = [UInt8](); result.reserveCapacity(data.count * 2)
        for byte in data {
            if result.count.isMultiple(of: 131_072) { try Task.checkCancellation() }
            result.append(digits[Int(byte >> 4)]); result.append(digits[Int(byte & 15)])
        }
        var payload: [String: Any] = ["op":"send_attachment", "peer":transport, "client_id":clientID,
                                      "kind":kind, "filename":filename, "mime":mime,
                                      "data_hex":String(decoding: result, as: UTF8.self)]
        if let caption { payload["caption"] = caption }
        try Task.checkCancellation()
        return try JSONSerialization.data(withJSONObject: payload)
    }
    func sendAttachment(peer: String, clientID: String, kind: AttachmentKind, filename: String, mime: String, data: Data, caption: String? = nil) async throws -> String {
        let c = try contact(peer)
        guard SpyderNativeAttachmentInfo(kind: kind.rawValue, filename: filename, mime: mime, bytes: data.count).valid, clientID.utf8.count == 32,
              clientID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let request = try await Self.attachmentRequest(transport: c.transport, clientID: clientID, kind: kind.rawValue,
                                                       filename: filename, mime: mime, data: data, caption: caption)
        try check()
        let response = try await channel.command(request)
        try check()
        let reply = try JSONDecoder().decode(Result<Commit>.self, from: response)
        guard reply.ok, reply.value.committed, !reply.value.id.isEmpty else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        notify(); return reply.value.id
    }
    func fetchAttachment(peer: String, id: String) async throws -> AttachmentProgress {
        let progress: AttachmentProgress = try await call(["op":"fetch_attachment", "peer":try contact(peer).transport, "id":id])
        guard (0...(SpyderNativeAttachmentInfo.maxBytes / 32_768)).contains(progress.missing), progress.pending == (progress.missing > 0) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        return progress
    }
    func exportAttachment(peer: String, id: String, outgoing: Bool) async throws -> (filename: String, mime: String, kind: AttachmentKind, data: Data) {
        let result: AttachmentExport = try await call(["op":"export_attachment", "peer":try contact(peer).transport, "id":id, "outgoing":outgoing])
        let bytes = try await Self.decodeAttachmentHex(result.data_hex)
        try check()
        return (result.filename, result.mime, result.kind, bytes)
    }
    nonisolated static func decodeAttachmentHex(_ text: String) async throws -> Data {
        try Task.checkCancellation()
        guard text.utf8.count <= attachmentPageBytes * 2 else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let hex = Array(text.utf8)
        guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        func nibble(_ b: UInt8) throws -> UInt8 {
            if (48...57).contains(b) { return b-48 }; if (97...102).contains(b) { return b-87 }; throw SpyderMessengerCutoverPolicy.Failure.unavailable
        }
        var data = Data(capacity: hex.count/2)
        for i in stride(from: 0, to: hex.count, by: 2) {
            if i.isMultiple(of: 131_072) { try Task.checkCancellation() }
            data.append(try (nibble(hex[i]) << 4) | nibble(hex[i+1]))
        }
        return data
    }
    private func exportAttachmentPages(peer: String, id: String, outgoing: Bool, info: SpyderNativeAttachmentInfo,
                                       checkScope: () throws -> Void) async throws -> Data {
        let transport = try contact(peer).transport
        var result = Data(); result.reserveCapacity(info.bytes)
        while result.count < info.bytes {
            try check(); try checkScope()
            let offset = result.count
            let page: AttachmentPage = try await call(["op":"export_attachment_page", "peer":transport, "id":id, "outgoing":outgoing, "offset":offset])
            try checkScope()
            let expected = min(Self.attachmentPageBytes, info.bytes - offset)
            let end = offset + expected
            guard page.offset == offset, page.total == info.bytes, page.filename == info.filename,
                  page.mime == info.mime, page.kind.rawValue == info.kind, page.next == (end < info.bytes ? end : nil),
                  page.data_hex.utf8.count == expected * 2 else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            let bytes = try await Self.decodeAttachmentHex(page.data_hex)
            try check(); try checkScope()
            result.append(bytes)
        }
        return result
    }
    /// No plaintext is returned until Rust has authenticated every chunk and
    /// verified the complete file digest. Use a monotonic timeout for stalled peers.
    func downloadAttachment(peer: String, id: String, outgoing: Bool, info: SpyderNativeAttachmentInfo,
                            progress: (Int, Int) throws -> Void) async throws -> Data {
        guard info.valid else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let total = (info.bytes + 32_767) / 32_768
        try progress(outgoing ? total : 0, total)
        if !outgoing {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(900))
            var stall = clock.now.advanced(by: .seconds(30)), previous = total
            while true {
                try Task.checkCancellation(); try check()
                guard clock.now < deadline, clock.now < stall else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                let state = try await fetchAttachment(peer: peer, id: id)
                guard state.missing <= previous else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                if state.missing < previous { previous = state.missing; stall = clock.now.advanced(by: .seconds(30)) }
                try progress(total - state.missing, total)
                if !state.pending { break }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        try Task.checkCancellation()
        let bytes: Data
        if info.bytes > Self.attachmentPageBytes {
            bytes = try await exportAttachmentPages(peer: peer, id: id, outgoing: outgoing, info: info) { try progress(total, total) }
        } else {
            let file = try await exportAttachment(peer: peer, id: id, outgoing: outgoing)
            guard file.filename == info.filename, file.mime == info.mime, file.kind.rawValue == info.kind, file.data.count == info.bytes else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            bytes = file.data
        }
        try Task.checkCancellation(); try progress(total, total)
        return bytes
    }
    func markRead(peer: String, ids: Set<String>) async throws {
        _ = try await markReadConfirmed(peer: peer, ids: ids, authorized: { true })
    }
    // An item can slide out of the current window while awaiting history.
    // A successful command for A must never suppress a later retry for B.
    func markReadConfirmed(peer: String, ids: Set<String>, authorized: @MainActor () -> Bool) async throws -> Set<String> {
        let c = try contact(peer)
        guard !ids.isEmpty, authorized() else { return [] }
        let incoming = Set(try await rows(peer, pages: historyPages[peer] ?? 8, stopAfterFinding: ids)
            .filter { !$0.outgoing && !$0.local_read }.map(\.id))
        let targets = ids.intersection(incoming).sorted()
        var committed: Set<String> = []
        defer { if !committed.isEmpty { notify() } }
        for id in targets {
            guard authorized() else { break }
            try await ack(["op":"mark_read", "peer":c.transport, "id":id])
            committed.insert(id)
        }
        return committed
    }
    func typing(peer: String, active: Bool) async throws {
        try await ack(["op":"typing", "peer":try contact(peer).transport, "active":active])
    }
    func presence(active: Bool) async throws {
        try check()
        var failed = false
        for c in Array(peers.values) {
            do { try await ack(["op":"presence", "peer":c.transport, "online":active]) }
            catch is CancellationError { throw CancellationError() }
            catch {
                // A blocked contact or a disabled activity preference is local
                // to one peer. Leave the Rust privacy decision authoritative.
                try check()
                failed = true
            }
        }
        if failed { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
    }
    private func notify() { for c in watchers.values { c.yield(()) } }
    func changes() -> AsyncStream<Void> {
        guard !closed else { return AsyncStream { $0.finish() } }
        let token = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        watchers[token] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.removeWatcher(token) } }
        if watcherTask == nil {
            // Install the subscription before yielding the initial refresh.
            // A concurrent commit is either in that snapshot or buffered here.
            let revisions = channel.changes()
            watcherTask = Task { [weak self] in
                var latest: UInt64?
                for await revision in revisions {
                    guard !Task.isCancelled, let self, !self.closed else { return }
                    guard latest != revision else { continue }
                    latest = revision
                    self.notify()
                }
            }
        }
        continuation.yield(())
        return stream
    }
    private func removeWatcher(_ token: UUID) {
        watchers.removeValue(forKey: token)
        if watchers.isEmpty { watcherTask?.cancel(); watcherTask = nil }
    }
    // Refresh before the pilot's 5-minute proof horizon. Keep the old session
    // only when Rust has verified every binding against the fresh state.
    func maintainPilot(sources: [SpyderIdentityProofSource], signed: Data) throws {
        try check()
        guard sources.count == 1, proofLoop == nil else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        proofContext = (try SpyderIdentityProofSync(sources: sources, command: channel.command), signed)
        renewedAt = .now
        proofLoop = Task { @MainActor [weak self] in
            var delay = 100
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, !self.closed else { return }
                guard self.pathGeneration != nil else { continue }
                do {
                    try await self.refreshPilotIfDue()
                    delay = 100
                } catch {
                    delay = 20
                }
            }
        }
    }

    func refreshPilotIfDue(force: Bool = false) async throws {
        guard let context = proofContext else { return }
        try check()
        if let renewing { return try await renewing.value }
        guard force || renewedAt.duration(to: .now) >= .seconds(80) else { return }
        let task = Task { @MainActor [weak self] in
            let retained = try await context.sync.refresh()
            guard let self else { throw CancellationError() }
            try self.check()
            if !retained {
                // Persistent conversations, pins and local drafts survive.
                // Old in-memory routes can no longer authorize any request.
                self.restoration?.cancel()
                for task in self.routeUpdates.values { task.cancel() }
                self.peers.removeAll()
                self.admitting.removeAll()
                self.notify()
                let name = try SpyderMessengerCutoverPolicy.name(self.own.username ?? "", prefix: false)
                let owner: String = try await self.call(["op":"resolve", "name":name])
                guard owner == self.own.id else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                try await self.ack(["op":"install_local", "identity":owner, "signed":try Self.object(context.signed)])
                self.retryKnownContacts(immediately: true)
            }
            self.renewedAt = .now
        }
        renewing = task
        defer { renewing = nil }
        try await task.value
    }

    // Only a verified, already installed public binding goes to the pilot.
    // Publication cannot delay local chat startup, enrollment or proof sync.
    func publishPilotBinding(_ signed: Data, origin: URL,
                             submit: @escaping @Sendable (URL, Data) async throws -> Data = {
                                 try await SpyderBoundedProofHTTP.submit($0, body: $1)
                             }) {
        guard !closed, origin.scheme == "https", !signed.isEmpty, signed.count <= 4096 else { return }
        let url = origin.appendingPathComponent("v1/messenger/devices")
        publication?.cancel()
        publication = Task { @MainActor [weak self] in
            for delay in [0, 2, 10, 45] {
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
                guard self?.closed == false, !Task.isCancelled else { return }
                do {
                    let receipt = try await submit(url, signed)
                    if let value = try? JSONDecoder().decode([String: Bool].self, from: receipt),
                       value == ["ok": true] { return }
                } catch is CancellationError { return }
                catch { continue }
            }
        }
    }

    func lock() {
        guard !closed else { return }; closed = true
        publication?.cancel(); publication = nil
        proofLoop?.cancel(); proofLoop = nil
        renewing?.cancel(); renewing = nil; proofContext = nil
        #if SPYDER_MESSENGER_V2 && SPYDER_MESSENGER_CALLS
        foregroundCalls?.shutdown(); foregroundCalls = nil
        #endif
        restorationDelay?.cancel(); restorationDelay = nil; restorationWakeRequested = false
        restoration?.cancel(); restoration = nil; known.removeAll(); previews.removeAll()
        for task in routeUpdates.values { task.cancel() }; routeUpdates.removeAll()
        watcherTask?.cancel(); watcherTask = nil
        for c in watchers.values { c.finish() }; watchers.removeAll(); peers.removeAll(); connecting.removeAll()
        admitting.removeAll()
        let channel = self.channel
        Task { await channel.close() }
    }
}
