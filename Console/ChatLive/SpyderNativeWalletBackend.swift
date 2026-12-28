import Foundation

/// The application supplies a real native host, never a legacy HTTP service.
/// Closures must own the same host and close it on cancellation/logout.
struct SpyderNativeCommandChannel: Sendable {
    let command: @Sendable (Data) async throws -> Data
    let close: @Sendable () async -> Void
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
    static let limit = 64
    static func decode(_ data: Data, owner: String) throws -> [Self] {
        guard data.count <= 16_384 else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let items = try JSONDecoder().decode([Self].self, from: data)
        guard items.count <= limit, Set(items.map(\.identity)).count == items.count,
              items.allSatisfy({ item in
                  item.identity != owner && item.identity.utf8.count == 64 &&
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
    private struct PeerActivity: Decodable { let online: Bool; let typing: Bool }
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
    private let peerStore: SpyderKnownPeerStore?
    private var known: [SpyderKnownPeer] = []
    private var restorationRetryAfter = ContinuousClock.now
    private var restoration: Task<Void, Never>?
    private var closed = false
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var watcherTask: Task<Void, Never>?
    private var revision: UInt64?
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
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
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
    func profile() async throws -> SpyderChatPerson { try check(); return own }
    func contacts() async throws -> [SpyderChatPerson] {
        try check(); startRestoringContacts(); return peers.values.map(\.person).sorted { $0.id < $1.id }
    }
    /// Retry only known names, using the same verified resolve/binding path as an
    /// explicit connect. A retired/reassigned name is never silently redirected.
    /// Failures preserve hints for a later unlock or manual search.
    private func startRestoringContacts() {
        guard restoration == nil, !closed, ContinuousClock.now >= restorationRetryAfter else { return }
        let hints = known.filter { peers[$0.identity] == nil && !connecting.contains($0.identity) }
        guard !hints.isEmpty else { return }
        restorationRetryAfter = ContinuousClock.now.advanced(by: .seconds(60))
        restoration = Task { [weak self] in
            defer { self?.restoration = nil; self?.restorationRetryAfter = ContinuousClock.now.advanced(by: .seconds(60)) }
            for hint in hints {
                guard let self, !self.closed, !Task.isCancelled else { return }
                if self.peers[hint.identity] != nil || self.connecting.contains(hint.identity) { continue }
                _ = try? await self.connect(name: hint.name, expectedIdentity: hint.identity)
            }
        }
    }
    func retryKnownContacts() { startRestoringContacts() }
    private func remember(identity: String, name: String) throws {
        guard let peerStore else { return }
        var next = known
        let hint = SpyderKnownPeer(identity: identity, name: name)
        if let index = next.firstIndex(where: { $0.identity == identity }) { next[index] = hint }
        else { next.append(hint) }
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
        let name = try SpyderMessengerCutoverPolicy.name(input, prefix: false)
        let identity: String = try await call(["op":"resolve", "name":name])
        guard Self.hexID(identity), identity != own.id, expectedIdentity == nil || expectedIdentity == identity,
              connecting.insert(identity).inserted else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        defer { connecting.remove(identity) }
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
        guard let transport = verifiedTransport, !transport.isEmpty, transport.utf8.count <= 128, peers[identity].map({ $0.transport == transport }) ?? true else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        for address in plan.addresses {
            try Task.checkCancellation()
            _ = try? await ack(["op":"address", "peer":transport, "address":address])
        }
        try Task.checkCancellation()
        let localName = try SpyderMessengerCutoverPolicy.name(own.username ?? "", prefix: false)
        try await SpyderPrekeyWait.untilReady {
            try await self.call(["op":"ensure_session", "peer":transport, "local_name":localName])
        }
        let handle: String = try await call(["op":"conversation", "peer":transport])
        guard !handle.isEmpty, handle.utf8.count <= 256, peers[identity].map({ $0.handle == handle }) ?? true else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        let person = Self.person(identity, name)
        try check(); try remember(identity: identity, name: name)
        peers[identity] = Contact(person: person, transport: transport, handle: handle)
        notify(); return person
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
    func conversations() async throws -> [SpyderConversationSummary] {
        var output: [SpyderConversationSummary] = []
        for person in try await contacts() {
            let rows = try await rows(person.id, pages: 8)
            let last = rows.first.map { model($0, peer: person.id) }
            // Activity is ephemeral and authenticated; a stale/unavailable binding is not online.
            let activity: PeerActivity? = try? await call(["op":"peer_activity", "peer":try contact(person.id).transport])
            let privacy = try await localState(peer: person.id).privacy
            output.append(SpyderConversationSummary(peer: person, preferences: .init(muted: privacy?.muted == true, hidden: false),
                last_message: nil, unread_count: rows.filter { !$0.outgoing && !$0.local_read }.count,
                online: privacy?.blocked != true && privacy?.share_activity != false && activity?.online == true, typing: privacy?.blocked != true && privacy?.share_activity != false && activity?.typing == true, nativeLastMessage: last))
        }
        return output
    }
    func send(peer: String, text: String, clientID: String) async throws {
        let c = try contact(peer)
        let commit: Commit = try await call(["op":"send", "peer":c.transport, "text":text, "client_id":clientID])
        guard commit.committed, !commit.id.isEmpty else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        notify()
    }
    struct ContactPrivacy: Decodable, Equatable {
        let blocked: Bool; let muted: Bool; let share_read: Bool; let share_activity: Bool
    }
    struct LocalState: Decodable, Equatable {
        let privacy: ContactPrivacy?
        let favorite_contact: Bool?; let hidden_contact: Bool?; let pinned: Bool; let archived: Bool; let pinned_message: String?; let draft: String; let draft_reply: String?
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
        try await commitAction(["op":"send", "peer":try contact(peer).transport, "text":text, "reply_to":reply, "client_id":clientID])
    }
    /// Only the active composer owns its draft. Forwards bypass this path.
    /// Rust clears an exact draft in the same transaction as a new event.
    /// An idempotent replay returns early, so confirm that draft separately.
    func sendComposerDraft(peer: String, text: String, reply: String?, clientID: String,
                           authorized: @MainActor () -> Bool,
                           saved: @MainActor (LocalState) -> Void) async throws -> LocalState? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 2_000, clean.utf8.count <= 10_000, authorized() else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        let stored = try await changeLocal(peer: peer, change: .draft(clean, reply))
        guard authorized(), stored.privacy?.blocked == false, stored.draft.utf8.elementsEqual(clean.utf8),
              stored.draft_reply == reply else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        saved(stored)
        if let reply {
            try await sendReply(peer: peer, text: clean, reply: reply, clientID: clientID)
        } else {
            try await send(peer: peer, text: clean, clientID: clientID)
        }
        // The event is committed now. A failed refresh is never a send failure.
        guard authorized(), let current = try? await localState(peer: peer), authorized() else { return nil }
        guard current.draft.utf8.elementsEqual(clean.utf8), current.draft_reply == reply else { return current }
        return try? await changeLocal(peer: peer, change: .draft("", nil))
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
        continuation.yield(())
        if watcherTask == nil {
            // Local ABI revision polling only, not HTTP polling. A native event
            // callback can replace this without changing the Wallet contract.
            watcherTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { break }
                    guard let self, !self.closed else { break }
                    do {
                        let revision: UInt64 = try await self.call(["op":"changes"])
                        if self.revision != revision { self.revision = revision; self.notify() }
                    } catch { if self.closed || Task.isCancelled { break } }
                }
            }
        }
        return stream
    }
    private func removeWatcher(_ token: UUID) {
        watchers.removeValue(forKey: token)
        if watchers.isEmpty { watcherTask?.cancel(); watcherTask = nil }
    }
    func lock() {
        guard !closed else { return }; closed = true
        #if SPYDER_MESSENGER_V2 && SPYDER_MESSENGER_CALLS
        foregroundCalls?.shutdown(); foregroundCalls = nil
        #endif
        restoration?.cancel(); restoration = nil; known.removeAll()
        watcherTask?.cancel(); watcherTask = nil
        for c in watchers.values { c.finish() }; watchers.removeAll(); peers.removeAll(); connecting.removeAll()
        let channel = self.channel
        Task { await channel.close() }
    }
}
