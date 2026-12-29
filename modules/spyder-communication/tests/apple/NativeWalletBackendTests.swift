import Foundation

// The channel must subscribe synchronously. The host can publish before the
// first consumer resumes, including between changes() and its initial read.
private final class RevisionSource: @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [AsyncStream<UInt64>.Continuation] = []

    func subscribe() -> AsyncStream<UInt64> {
        let (stream, writer) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lock.withLock { streams.append(writer) }
        return stream
    }
    var subscriptions: Int { lock.withLock { streams.count } }
    @discardableResult func emit(_ revision: UInt64, on index: Int) -> Bool {
        let writer = lock.withLock { streams[index] }
        if case .terminated = writer.yield(revision) { return false }
        return true
    }
}

private actor HostDouble {
    let revisions = RevisionSource()
    let own = String(repeating: "a", count: 64), remote = String(repeating: "b", count: 64)
    var commands: [String] = []; var closed = false; var committed = true; var wrongOwner = false; var blockHistory = false
    var mediaFetches = 0; var mediaHistory = false; var badMediaExport = false
    var badPage = false
    func corruptPage(_ value: Bool) { badPage = value }
    private var holdRecovery = false
    func suspendRecovery(_ value: Bool) { holdRecovery = value }
    func waitForRecovery() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !commands.contains("network_reconnected") {
            precondition(ContinuousClock.now < deadline, "Missing recovery command")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func enableMediaHistory() { mediaHistory = true }
    func corruptMediaExport() { badMediaExport = true }
    func resetMediaExport() { badMediaExport = false }
    var blocked = false; var shareRead = true; var shareActivity = true
    var stalePrivacyResponse = false
    func setBlocked() { blocked = true }
    func omitPrivacy() { stalePrivacyResponse = true }
    func restorePrivacy() { stalePrivacyResponse = false }
    var favoriteContact = false
    var hiddenContact = false
    var pinned = false; var archived = false; var pinnedMessage: String?; var draft = ""; var draftReply: String?
    var draftID: String?
    var composerAttempts: [String] = []
    var composerCommits: [String: (String, String?)] = [:]
    var loseCommit = false
    var loseCheck = false
    var wrongComposer = false
    func interruptComposer(loseLookup: Bool) { loseCommit = true; loseCheck = loseLookup }
    func redirectComposer() { wrongComposer = true }
    var sessionReply = "ready"
    var incoming: [SpyderMessageRequest] = []
    private var resolvedOwner: String?
    private var routePeer = "transport-remote"
    private var routeHandle = "verified-handle"
    private var withdrawAt: String?
    func route(owner: String, peer: String, handle: String) {
        resolvedOwner = owner; routePeer = peer; routeHandle = handle
    }
    func withdrawRequest(during op: String) { withdrawAt = op }
    var historyVersion: UInt64 = 1
    var wrongStamp = false
    func reviseHistory() { historyVersion += 1 }
    func misrouteStamp() { wrongStamp = true }
    var decisions: [String] = []
    var loseDecisionResponses = 0
    var rejectDecision = false
    func refuseDecisions() { rejectDecision = true }
    func setRequests(_ rows: [SpyderMessageRequest]) { incoming = rows }
    func loseNextDecisionResponse(count: Int = 1) { loseDecisionResponses = count }
    func setSessionReply(_ reply: String) { sessionReply = reply }
    func allowCommit() { committed = true }
    func rejectCommit() { committed = false }
    func setWrongOwner() { wrongOwner = true }
    func setBlockHistory() { blockHistory = true }
    func close() { closed = true }
    func command(_ data: Data) async throws -> Data {
        guard !closed, let p = try JSONSerialization.jsonObject(with: data) as? [String: Any], let op = p["op"] as? String else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        commands.append(op)
        if withdrawAt == op { incoming.removeAll(); withdrawAt = nil }
        let value: Any
        switch op {
        case "own_name": value = "owner.spyder"
        case "chain_height": value = 1
        case "refresh_chain":
            precondition(p["evidence"] as? [String] == ["proof-2", "proof-3"])
            precondition(p["snapshot"] as? String == "snapshot-3")
            value = !wrongOwner
        case "resolve": value = p["name"] as? String == "owner" && !wrongOwner ? own : (resolvedOwner ?? remote)
        case "search": value = [["name":"alex", "record":["identity_id":remote, "retired_at":NSNull()]], ["name":"alex-old", "record":["identity_id":remote, "retired_at":1]]]
        case "install_peer":
            if (p["signed"] as? [String: Any])?["reject"] as? Bool == true {
                return try JSONSerialization.data(withJSONObject: ["ok":false,"error":"command rejected"])
            }
            value = routePeer
        case "ensure_session": precondition(p["peer"] as? String == "transport-remote" && p["local_name"] as? String == "owner"); value = sessionReply
        case "message_requests":
            guard let known = p["known"] as? [String] else { preconditionFailure("missing owner-scoped filter") }
            precondition(known == known.sorted() && !known.contains(own))
            value = incoming.map { row -> [String: Any] in
                ["identity":row.identity, "name":row.name, "peer":row.peer, "handle":row.handle, "active":row.active]
            }
        case "resolve_request":
            precondition(p["peer"] as? String == "transport-remote" && p["handle"] as? String == "verified-handle")
            guard let action = p["decision"] as? String else { preconditionFailure("missing decision") }
            precondition(!incoming.isEmpty || decisions.last == action)
            decisions.append(action)
            if rejectDecision { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            incoming = []
            if loseDecisionResponses > 0 { loseDecisionResponses -= 1; throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            value = NSNull()
        case "conversation": value = routeHandle
        case "composer_draft":
            guard p["handle"] as? String == "verified-handle", p["peer"] as? String == "transport-remote",
                  let id = p["client_id"] as? String, let text = p["text"] as? String,
                  let checking = p["check_only"] as? Bool else { preconditionFailure("Wrong stage scope") }
            let reply = p["reply_to"] as? String
            if checking && loseCheck { loseCheck = false; throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            var event: Any = NSNull()
            if let prior = composerCommits[id] {
                precondition(prior.0.utf8.elementsEqual(text.utf8) && prior.1 == reply)
                event = String(repeating: "e", count: 32)
            } else if !checking {
                if !draft.utf8.elementsEqual(text.utf8) || draftReply != reply || draftID == nil { draftID = id }
                draft = text
                draftReply = reply
            }
            let state: [String:Any] = ["draft":draft, "draft_client_id":draftID.map { $0 as Any } ?? NSNull(),
                "draft_reply":draftReply.map { $0 as Any } ?? NSNull(), "pinned":pinned, "archived":archived,
                "privacy":["blocked":blocked, "muted":false,"share_read":shareRead,"share_activity":shareActivity]]
            value = ["handle":wrongComposer ? "other" : "verified-handle", "id":event, "state":state]
        case "send":
            precondition(p["peer"] as? String == "transport-remote")
            if let handle = p["composer_handle"] as? String {
                guard let id = p["client_id"] as? String, handle == "verified-handle", draftID == id,
                      let text = p["text"] as? String, text.utf8.elementsEqual(draft.utf8),
                      p["reply_to"] as? String == draftReply else { preconditionFailure("Unstaged send") }
                composerAttempts.append(id)
                if committed {
                    precondition(composerCommits[id] == nil)
                    composerCommits[id] = (draft, draftReply)
                    draft = ""; draftID = nil; draftReply = nil
                    if loseCommit { loseCommit = false; throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                }
                value = ["id":String(repeating: "e", count: 32), "committed":committed] as [String:Any]
            } else {
                precondition(p["keep_draft"] as? Bool == true)
                if p["reply_to"] != nil { precondition(p["reply_to"] as? String == "in" && p["client_id"] as? String == "reply-id") }
                value = ["id":"sent-id", "committed":committed]
            }
        case "edit_message":
            precondition(p["peer"] as? String == "transport-remote" && p["target"] as? String == "out" && p["text"] as? String == "edited" && p["revision"] as? Int == 2 && p["client_id"] as? String == "edit-id")
            value = ["id":"edit-event", "committed":committed]
        case "react_message":
            precondition(p["peer"] as? String == "transport-remote" && p["target"] as? String == "in" && p["revision"] as? Int == 1)
            precondition(p["emoji"] as? String == "👍" || p["emoji"] is NSNull)
            value = ["id":"reaction-event", "committed":committed]
        case "local_chat_state", "change_local_chat":
            precondition(p["handle"] as? String == "verified-handle")
            if op == "change_local_chat", let change = p["change"] as? [String: Any] {
                switch change["kind"] as? String {
                case "block_contact": blocked = change["value"] as? Bool == true
                case "share_read": shareRead = change["value"] as? Bool == true
                case "share_activity": shareActivity = change["value"] as? Bool == true
                case "hide_contact": hiddenContact = change["value"] as? Bool == true
                case "favorite_contact": favoriteContact = change["value"] as? Bool == true
                case "pin": pinned = change["value"] as? Bool == true
                case "archive": archived = change["value"] as? Bool == true
                case "pin_message": pinnedMessage = change["id"] as? String
                case "draft": draftID = nil; draft = change["text"] as? String ?? ""; draftReply = change["reply"] as? String
                default: preconditionFailure("invalid local mutation")
                }
            }
            var state: [String: Any] = ["favorite_contact":favoriteContact, "hidden_contact":hiddenContact, "pinned":pinned, "archived":archived, "pinned_message":pinnedMessage.map { $0 as Any } ?? NSNull(), "draft":draft, "draft_reply":draftReply.map { $0 as Any } ?? NSNull()]
            state["draft_client_id"] = draftID
            if !stalePrivacyResponse { state["privacy"] = ["blocked":blocked,"muted":false,"share_read":shareRead,"share_activity":shareActivity] }
            value = state
        case "hide_message":
            precondition(p["handle"] as? String == "verified-handle" && p["id"] as? String == "in"); value = NSNull()
        case "inbox_stamps":
            let targets = p["targets"] as? [[String:String]]
            precondition(targets == [["peer":"transport-remote","handle":"verified-handle"]])
            let visible = !blocked && shareActivity
            value = [["version":historyVersion, "handle":wrongStamp ? "other" : "verified-handle",
                      "online":visible, "typing":visible, "muted":false] as [String:Any]]
        case "peer_activity":
            precondition(p["peer"] as? String == "transport-remote"); value = ["typing":true,"online":true]
        case "send_attachment":
            precondition(p["peer"] as? String == "transport-remote" && p["kind"] as? String == "document")
            if p["filename"] as? String == "large.bin" {
                precondition((p["data_hex"] as? String)?.utf8.count == (1_048_576+3)*2)
            } else { precondition(p["data_hex"] as? String == "0001ff") }
            value = ["id":"media-id", "committed":committed]
        case "fetch_attachment":
            precondition(p["peer"] as? String == "transport-remote" && p["id"] as? String == "media-id")
            mediaFetches += 1; value = ["missing":mediaFetches <= 2 ? 1 : 0,"pending":mediaFetches <= 2]
        case "export_attachment": value = ["filename":"test.bin","mime":"application/octet-stream","kind":"document","data_hex":badMediaExport ? "0001" : "0001ff"]
        case "export_attachment_page":
            let offset = p["offset"] as? Int ?? -1
            let total = 1_048_576 + 3
            precondition(p["peer"] as? String == "transport-remote" && p["id"] as? String == "media-id" && (offset == 0 || offset == 1_048_576))
            value = ["filename":"large.bin", "mime":"application/octet-stream", "kind":"document", "offset":offset, "total":total,
                     "next":offset == 0 ? (badPage ? 1 : 1_048_576) as Any : NSNull(),
                     "data_hex":offset == 0 ? String(repeating:"a5",count:1_048_576) : "0001ff"]
        case "history_local":
            precondition(p["handle"] as? String == "verified-handle")
            if blockHistory { try await Task.sleep(for: .milliseconds(100)) }
            if p["limit"] as? Int == 1 {
                value = ["items":[["id":"request", "outgoing":false, "text":String(repeating:"a", count:777),
                    "created_ms":3000, "status":"delivered", "local_read":false, "has_attachment":true]], "next":NSNull()]
            } else if p["before"] != nil { value = ["items":[], "next":NSNull()] }
            else if mediaHistory { value = ["items":[["id":"media-id", "outgoing":false, "text":"", "created_ms":3000, "status":"delivered", "local_read":false, "has_attachment":true, "attachment_info":["kind":"document", "filename":"test.bin", "mime":"application/octet-stream", "bytes":3]], ["id":"invalid-media", "outgoing":false, "text":"", "created_ms":2000, "status":"delivered", "local_read":false, "has_attachment":true, "attachment_info":["kind":"document", "filename":"../unsafe", "mime":"application/octet-stream", "bytes":3]]], "next":NSNull()] }
            else { value = ["items":[["id":"out", "outgoing":true, "text":"queued", "created_ms":2000, "status":"queued", "local_read":false, "has_attachment":false, "reply_to":"in", "edit_revision":1], ["id":"in", "outgoing":false, "text":"hello", "created_ms":1000, "status":"delivered", "local_read":false, "has_attachment":false, "local_reaction":"👍", "remote_reaction":"❤️", "local_reaction_revision":1]], "next":1] }
        case "import_mailbox_plan":
            precondition((p["plan"] as? [String: Any])?["peer"] as? String == "transport-remote"); value = NSNull()
        case "mark_read": precondition(p["id"] as? String == "in"); value = NSNull()
        case "changes": preconditionFailure("Backend polled the native journal")
        case "mailbox_wake":
            precondition(p.count == 1)
            value = NSNull()
        case "network_reconnected":
            while holdRecovery { try await Task.sleep(for: .milliseconds(5)) }
            value = NSNull()
        case "update_chain", "prepare_signal", "install_local", "address", "establish", "presence", "typing": value = NSNull()
        default: throw SpyderMessengerCutoverPolicy.Failure.unsupported
        }
        return try JSONSerialization.data(withJSONObject: ["ok":true, "value":value])
    }
    func channel() -> SpyderNativeCommandChannel {
        .init(command: { try await self.command($0) }, close: { await self.close() },
              changes: { self.revisions.subscribe() })
    }
}
@main struct NativeWalletBackendTests {
    @MainActor private static func make(_ host: HostDouble, store: SpyderKnownPeerStore? = nil) async throws -> SpyderNativeWalletBackend {
        try await SpyderNativeWalletBackend.open(channel: host.channel(), name:"owner.spyder", identity:host.own, evidence:[], snapshot:"fixture", signedLocal:Data("{}".utf8), peerStore:store) { _, _ in
            .init(signedBinding:Data("{}".utf8), addresses:["/ip4/127.0.0.1/tcp/8000"])
        }
    }
    @MainActor private static func interruptedDraft() async throws {
        let host = HostDouble()
        let backend = try await make(host)
        defer { backend.lock() }
        let peer = try await backend.prepareConversation(name: "alex.spyder", expectedIdentity: host.remote)
        try await backend.establishSession(peer: peer.id)
        let reply = String(repeating: "d", count: 32)
        let first = UUID().uuidString.lowercased()
        let next = UUID().uuidString.lowercased()
        let text = "É"
        await host.rejectCommit()
        do {
            _ = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: reply, clientID: first,
                authorized: { true }, saved: { precondition($0.draft_client_id == first) })
            preconditionFailure("Rejected commit appeared successful")
        } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let restored = try await backend.localState(peer: peer.id)
        precondition(restored.retryID(text: text, reply: reply) == first)
        precondition(restored.retryID(text: text, reply: nil) == nil)
        precondition(restored.retryID(text: "E\u{0301}", reply: reply) == nil)
        await host.allowCommit()
        await host.interruptComposer(loseLookup: false)
        let recovered = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: reply, clientID: next,
            authorized: { true }, saved: { precondition($0.draft_client_id == first) })
        precondition(recovered?.draft == "" && recovered?.draft_client_id == nil)
        var attempts = await host.composerAttempts
        precondition(attempts == [first, first])
        await host.interruptComposer(loseLookup: true)
        do {
            _ = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: reply, clientID: next,
                authorized: { true }, saved: { precondition($0.draft_client_id == next) })
            preconditionFailure("Unknown status became success")
        } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let again = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: reply, clientID: next,
            authorized: { true }, saved: { _ in preconditionFailure("Restaged an existing commit") })
        precondition(again?.draft == "")
        attempts = await host.composerAttempts
        precondition(attempts == [first, first, next])
        let inJournal = await host.composerCommits.count
        precondition(inJournal == 2)
        await host.redirectComposer()
        do {
            _ = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: reply, clientID: UUID().uuidString.lowercased(),
                authorized: { true }, saved: { _ in preconditionFailure("Accepted wrong route") })
            preconditionFailure("Wrong peer accepted")
        } catch SpyderMessengerCutoverPolicy.Failure.contextChanged {}
        let finalAttempts = await host.composerAttempts
        precondition(finalAttempts == attempts)
        print("PASS encrypted draft attempt reuse, exact UTF-8 and reply scope, lost commit response, interrupted lookup, explicit repeat")
    }

    @MainActor private static func firstDraft() async throws {
        let host = HostDouble()
        let backend = try await make(host)
        defer { backend.lock() }
        await host.setSessionReply("failed")
        let peer = try await backend.prepareConversation(name: "alex.spyder", expectedIdentity: host.remote)
        let prepared = await host.commands
        precondition(prepared.contains("install_peer") && prepared.contains("conversation"))
        precondition(!prepared.contains("ensure_session") && !prepared.contains("send"))
        let text = "Hello before the connection"
        _ = try await backend.changeLocal(peer: peer.id, change: .draft(text, nil))
        do {
            try await backend.establishSession(peer: peer.id)
            preconditionFailure("rejected prekey was accepted")
        } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let afterFailure = try await backend.localState(peer: peer.id)
        let failedTrace = await host.commands
        precondition(afterFailure.draft == text && !failedTrace.contains("send"))
        await host.setSessionReply("ready")
        try await backend.establishSession(peer: peer.id)
        let ready = try await backend.localState(peer: peer.id)
        precondition(ready.draft == text)
        await host.rejectCommit()
        do {
            _ = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: nil, clientID: "12345678-1234-1234-1234-123456789abc",
                                                    authorized: { true }, saved: { precondition($0.draft == text) })
            preconditionFailure("draft cleared after rejected commit")
        } catch {}
        let afterRejection = try await backend.localState(peer: peer.id)
        precondition(afterRejection.draft == text)
        await host.allowCommit()
        let committed = try await backend.sendComposerDraft(peer: peer.id, text: text, reply: nil,
            clientID: "12345678-1234-1234-1234-123456789abc", authorized: { true }, saved: { precondition($0.draft == text) })
        precondition(committed?.draft == "")
        let trace = await host.commands
        precondition(trace.firstIndex(of: "change_local_chat")! < trace.firstIndex(of: "ensure_session")!)
        precondition(trace.firstIndex(of: "ensure_session")! < trace.firstIndex(of: "send")!)
        print("PASS first draft before prekey, retained through rejected handshake and commit, cleared after durable retry")
    }

    @MainActor private static func peerCapacity() async throws {
        let owner = String(repeating: "a", count: 64)
        let hints: [SpyderKnownPeer] = (1...129).map { i in
            let suffix = String(i, radix: 16)
            return SpyderKnownPeer(identity: String(repeating: "0", count: 64 - suffix.count) + suffix,
                                   name: String(repeating: "x", count: 32 - suffix.count) + suffix)
        }
        precondition(SpyderKnownPeer.limit == 128)
        for count in [0, 1, 64, 65, 128, 129] {
            let records = Array(hints.prefix(count))
            let bytes = try JSONEncoder().encode(records)
            if count <= 128 {
                precondition(bytes.count <= 16_384)
                let decoded = try SpyderKnownPeer.decode(bytes, owner: owner)
                precondition(decoded == records)
            } else {
                // The count limit must also reject short records under the byte budget.
                let short = records.map { SpyderKnownPeer(identity: $0.identity, name: String($0.name.suffix(5))) }
                let compact = try JSONEncoder().encode(short)
                precondition(compact.count <= 16_384)
                do { _ = try SpyderKnownPeer.decode(compact, owner: owner); preconditionFailure("129 hints accepted") } catch {}
            }
        }
        let full = try JSONEncoder().encode(Array(hints.prefix(128)))
        let padded = full + Data(repeating: 32, count: 16_384 - full.count)
        let exact = try SpyderKnownPeer.decode(padded, owner: owner)
        precondition(exact.count == 128)
        do { _ = try SpyderKnownPeer.decode(padded + Data([32]), owner: owner); preconditionFailure("oversize hints accepted") } catch {}

        for count in [64, 128] {
            let host = HostDouble()
            var bytes = try JSONEncoder().encode(Array(hints.prefix(count)))
            let original = bytes
            let store = SpyderKnownPeerStore(load: { bytes }, save: { bytes = $0 })
            let backend = try await make(host, store: store)
            defer { backend.lock() }
            if count == 64 {
                _ = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
                let after = try SpyderKnownPeer.decode(bytes, owner: host.own)
                precondition(after.count == 65 && after.last?.identity == host.remote)
            } else {
                do {
                    _ = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
                    preconditionFailure("full store accepted another peer")
                } catch SpyderFirstMessageError.capacity {}
                let trace = await host.commands
                precondition(bytes == original && !trace.contains("install_peer"))
            }
        }
        print("PASS known peer bounds 0/1/64/65/128/129, full-length names, 16 KiB item and no eviction")
    }

    @MainActor private static func firstIncoming() async throws {
        let host = HostDouble()
        let backend = try await make(host)
        defer { backend.lock() }
        let request = SpyderMessageRequest(identity: host.remote, name: "alex", peer: "transport-remote",
                                           handle: "verified-handle", active: true)
        await host.setRequests([request])
        let listed = try await backend.messageRequests()
        let before = try await backend.contacts()
        let trace = await host.commands
        precondition(listed == [request] && before.isEmpty)
        precondition(!trace.contains("mark_read") && !trace.contains("history_local") &&
                     !trace.contains("ensure_session") && !trace.contains("resolve_request"))
        let preview = try await backend.requestPreview(request)
        precondition(preview.0 == String(repeating: "a", count: 500) && preview.1)
        let previewTrace = await host.commands
        precondition(previewTrace.contains("history_local") && !previewTrace.contains("fetch_attachment") &&
                     !previewTrace.contains("mark_read") && !previewTrace.contains("resolve_request"))
        for forged in [
            SpyderMessageRequest(identity: host.own, name: "alex", peer: request.peer, handle: request.handle, active: true),
            SpyderMessageRequest(identity: host.remote, name: "other", peer: request.peer, handle: request.handle, active: true),
            SpyderMessageRequest(identity: host.remote, name: "alex", peer: "another-peer", handle: request.handle, active: true),
            SpyderMessageRequest(identity: host.remote, name: "alex", peer: request.peer, handle: "another-handle", active: true)
        ] {
            do { _ = try await backend.decide(forged, decision: .accept); preconditionFailure("forged request accepted") }
            catch SpyderFirstMessageError.invalidRequest {}
        }
        let rejected = await host.commands
        precondition(!rejected.contains("resolve_request"))
        for payload in [
            [request, request],
            [SpyderMessageRequest(identity: host.own, name: "alex", peer: request.peer, handle: request.handle, active: true)],
            [SpyderMessageRequest(identity: String(repeating: "0", count: 64), name: "alex", peer: request.peer, handle: request.handle, active: true)],
            [SpyderMessageRequest(identity: host.remote, name: "alex", peer: request.peer, handle: "invalid handle", active: true)]
        ] {
            await host.setRequests(payload)
            do { _ = try await backend.messageRequests(); preconditionFailure("invalid request list accepted") }
            catch SpyderFirstMessageError.invalidRequest {}
        }

        for action in [SpyderRequestDecision.decline, .block] {
            let other = HostDouble()
            await other.setRequests([request])
            let isolated = try await make(other)
            defer { isolated.lock() }
            let person = try await isolated.decide(request, decision: action)
            let visible = try await isolated.contacts()
            let pending = try await isolated.messageRequests()
            let commands = await other.commands
            let actions = await other.decisions
            precondition(person == nil && pending.isEmpty && visible.isEmpty && actions == [action.rawValue])
            precondition(!commands.contains("mark_read") && !commands.contains("conversation") &&
                         !commands.contains("install_peer") && !commands.contains("ensure_session"))
        }

        let refused = HostDouble()
        await refused.setRequests([request])
        await refused.refuseDecisions()
        var journal: Data?
        let rollback = try await make(refused, store: SpyderKnownPeerStore(load: { journal }, save: { journal = $0 }))
        do { _ = try await rollback.decide(request, decision: .accept); preconditionFailure("rejected host decision accepted") }
        catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let stillPending = try await rollback.messageRequests()
        let restored = try SpyderKnownPeer.decode(journal ?? Data(), owner: refused.own)
        let afterRollback = try await rollback.contacts()
        precondition(stillPending == [request] && restored.isEmpty && afterRollback.isEmpty)
        rollback.lock()

        let stored = HostDouble()
        var saved: Data?
        var fail = true
        let store = SpyderKnownPeerStore(load: { saved }, save: {
            if fail { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            saved = $0
        })
        let recipient = try await make(stored, store: store)
        defer { recipient.lock() }
        await stored.setRequests([request])
        do { _ = try await recipient.decide(request, decision: .accept); preconditionFailure("ignored storage failure") }
        catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let pending = try await recipient.messageRequests()
        let noDecision = await stored.decisions
        let noContacts = try await recipient.contacts()
        precondition(pending == [request] && noDecision.isEmpty && noContacts.isEmpty && saved == nil)
        fail = false
        await stored.loseNextDecisionResponse()
        let accepted = try await recipient.decide(request, decision: .accept)
        let known = try await recipient.contacts()
        let remaining = try await recipient.messageRequests()
        let retries = await stored.decisions
        let activeTrace = await stored.commands
        guard let accepted else { preconditionFailure("no accepted contact") }
        precondition(known == [accepted] && accepted.id == stored.remote && remaining.isEmpty)
        precondition(retries == ["accept", "accept"] && saved != nil && !activeTrace.contains("mark_read"))
        if let routeRefresh = activeTrace.firstIndex(of: "install_peer") {
            precondition(routeRefresh > activeTrace.lastIndex(of: "resolve_request")!)
        }
        precondition(!activeTrace.contains("ensure_session"))
        do { _ = try await recipient.decide(request, decision: .accept); preconditionFailure("replayed stale request") }
        catch SpyderFirstMessageError.invalidRequest {}

        for valid in [false, true] {
            let remote = HostDouble()
            let offline = SpyderMessageRequest(identity: remote.remote, name: "alex", peer: request.peer,
                                               handle: valid ? request.handle : "replaced-handle", active: false)
            await remote.setRequests([offline])
            let other = try await make(remote)
            defer { other.lock() }
            if valid {
                let connected = try await other.decide(offline, decision: .accept)
                precondition(connected?.id == remote.remote)
            } else {
                do { _ = try await other.decide(offline, decision: .accept); preconditionFailure("inactive route switched") }
                catch SpyderFirstMessageError.identityChanged {}
            }
            let pass = await remote.commands
            precondition(pass.contains("install_peer") && pass.contains("conversation"))
            precondition(pass.contains("resolve_request") == valid && !pass.contains("mark_read"))
            precondition(pass.contains("address") == valid)
        }
        print("PASS requests stay private until approval, forged input, decline/block, lost acceptance response, storage failure, inactive revalidation")
    }

    @MainActor private static func identityContinuity() async throws {
        let host = HostDouble()
        var journal: Data?
        let store = SpyderKnownPeerStore(load: { journal }, save: { journal = $0 })
        let backend = try await make(host, store: store)
        defer { backend.lock() }
        let original = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
        let saved = journal
        let another = String(repeating: "c", count: 64)
        for (owner, peer, handle) in [
            (host.remote, "switched-peer", "verified-handle"),
            (host.remote, "transport-remote", "switched-handle"),
            (another, "transport-remote", "different-handle"),
            (another, "different-peer", "verified-handle"),
            (another, "invalid peer", "different-handle"),
            (another, "different-peer", "invalid handle")
        ] {
            await host.route(owner: owner, peer: peer, handle: handle)
            do {
                _ = try await backend.prepareConversation(name: "diana", expectedIdentity: owner)
                preconditionFailure("switched or aliased endpoint")
            } catch SpyderFirstMessageError.identityChanged {}
        }
        let contacts = try await backend.contacts()
        let trace = await host.commands
        precondition(saved == journal && contacts == [original])
        precondition(trace.filter { $0 == "address" }.count == 1 && !trace.contains("ensure_session"))
        let row = SpyderMessageRequest(identity: another, name: "diana", peer: "other-peer", handle: "other-handle", active: true)
        let third = String(repeating: "d", count: 64)
        for (id, peer, handle) in [
            (another, "new-peer", "new-handle"),
            (third, row.peer, "new-handle"),
            (third, "transport-remote", "new-handle"),
            (third, "new-peer", "verified-handle")
        ] {
            await host.setRequests([row, .init(identity: id, name: "boris", peer: peer, handle: handle, active: true)])
            do { _ = try await backend.messageRequests(); preconditionFailure("ambiguous request list") }
            catch SpyderFirstMessageError.invalidRequest {}
        }
        print("PASS peer and local history ownership, duplicate requests, no stale address hints")
    }

    @MainActor private static func withdrawnRequest() async throws {
        let host = HostDouble()
        var journal: Data?
        let store = SpyderKnownPeerStore(load: { journal }, save: { journal = $0 })
        let backend = try await make(host, store: store)
        defer { backend.lock() }
        let request = SpyderMessageRequest(identity: host.remote, name: "alex", peer: "transport-remote",
                                           handle: "verified-handle", active: true)
        await host.setRequests([request])
        await host.withdrawRequest(during: "history_local")
        do { _ = try await backend.requestPreview(request); preconditionFailure("stale preview disclosed") }
        catch SpyderFirstMessageError.invalidRequest {}
        await host.setRequests([request])
        await host.withdrawRequest(during: "local_chat_state")
        do { _ = try await backend.decide(request, decision: .accept); preconditionFailure("stale request accepted") }
        catch SpyderFirstMessageError.invalidRequest {}
        let contacts = try await backend.contacts(), trace = await host.commands
        precondition(journal == nil && contacts.isEmpty && !trace.contains("resolve_request"))
        precondition(!trace.contains("mark_read") && !trace.contains("ensure_session"))
        print("PASS preview and acceptance both revalidate after suspended reads")
    }

    @MainActor private static func reconcileRequests() async throws {
        let sender = HostDouble()
        let request = SpyderMessageRequest(identity: sender.remote, name: "alex", peer: "transport-remote",
                                           handle: "verified-handle", active: true)
        var journal: Data?
        let store = SpyderKnownPeerStore(load: { journal }, save: { journal = $0 })
        let backend = try await make(sender, store: store)
        await sender.setRequests([request])
        do {
            _ = try await backend.prepareConversation(name: "alex", expectedIdentity: sender.remote)
            preconditionFailure("directory consumed an incoming request")
        } catch SpyderFirstMessageError.pendingRequest {}
        let commands = await sender.commands
        precondition(journal == nil && !commands.contains("install_peer") && !commands.contains("resolve_request"))

        // Simulate a committed native decision with both acknowledgements lost.
        await sender.loseNextDecisionResponse(count: 2)
        do {
            _ = try await backend.decide(request, decision: .accept)
            preconditionFailure("ambiguous acknowledgement reported success")
        } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let saved = try SpyderKnownPeer.decode(journal ?? Data(), owner: sender.own)
        precondition(saved.map(\.identity) == [sender.remote])
        backend.lock()
        let acceptedHost = HostDouble()
        let accepted = try await make(acceptedHost, store: store)
        for _ in 0..<100 {
            if try await accepted.contacts().count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let restored = try await accepted.contacts()
        precondition(restored.map(\.id) == [sender.remote])
        accepted.lock()

        // Same hint, but lock happened before the native decision committed.
        let pendingHost = HostDouble()
        await pendingHost.setRequests([request])
        let pending = try await make(pendingHost, store: store)
        _ = try await pending.contacts()
        for _ in 0..<100 {
            if pending.restorationStatus == .complete { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let noContacts = try await pending.contacts()
        let stillPending = try await pending.messageRequests()
        let hints = try SpyderKnownPeer.decode(journal ?? Data(), owner: pendingHost.own)
        let trace = await pendingHost.commands
        precondition(hints.isEmpty && noContacts.isEmpty && stillPending == [request])
        precondition(!trace.contains("install_peer") && !trace.contains("resolve_request"))
        pending.lock()
        print("PASS directory cannot skip pending requests, double lost acknowledgement, both sides of restart boundary")
    }

    @MainActor private static func blockedReview() async throws {
        let host = HostDouble()
        await host.setBlocked()
        let backend = try await make(host)
        defer { backend.lock() }
        do {
            _ = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
            preconditionFailure("blocked conversation opened without confirmation")
        } catch SpyderFirstMessageError.blocked {}
        let empty = try await backend.contacts()
        precondition(empty.isEmpty)
        let person = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote, reviewingBlocked: true)
        do {
            _ = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
            preconditionFailure("cached conversation bypassed blocked review")
        } catch SpyderFirstMessageError.blocked {}
        do {
            try await backend.establishSession(peer: person.id)
            preconditionFailure("blocked conversation connected")
        } catch SpyderFirstMessageError.blocked {}
        let trace = await host.commands
        precondition(!trace.contains("ensure_session") && !trace.contains("change_local_chat"))
        let state = try await backend.changeLocal(peer: person.id, change: .blockContact(false))
        precondition(state.privacy?.blocked == false)
        try await backend.establishSession(peer: person.id)
        print("PASS blocked request can be reviewed, cannot connect until explicitly unblocked")
    }

    @MainActor private static func inboxInvalidation() async throws {
        let host = HostDouble()
        let backend = try await make(host)
        defer { backend.lock() }
        let remote = try await backend.prepareConversation(name:"alex", expectedIdentity:host.remote)
        let initial = try await backend.window(peer: remote.id)
        let first = try await backend.conversations()
        precondition(first[0].typing && first[0].unread_count == 1)
        let cold = await host.commands.filter { $0 == "history_local" }.count
        precondition(cold == 2)
        _ = try await backend.changeLocal(peer:remote.id, change:.shareActivity(false))
        for _ in 0..<10 {
            let warm = try await backend.conversations()
            precondition(!warm[0].typing && !warm[0].online && warm[0].unread_count == 1)
        }
        let warm = await host.commands.filter { $0 == "history_local" }.count
        precondition(warm == cold)
        await host.reviseHistory()
        let changed = try await backend.window(peer: remote.id)
        precondition(changed != initial)
        _ = try await backend.conversations()
        let refreshed = await host.commands.filter { $0 == "history_local" }.count
        precondition(refreshed == cold + 2)
        await host.misrouteStamp()
        do { _ = try await backend.conversations(); preconditionFailure("wrong handle reused") }
        catch SpyderFirstMessageError.identityChanged {}
        print("PASS inbox versions, changing privacy, 10 warm refreshes without history commands, rejected handle mismatch")
    }

    @MainActor private final class RestoreProbe {
        var calls = 0
        var paused = false
        var suspendFirstLookup = false
        var releaseLookup: CheckedContinuation<Void, Never>?
        var journal: Data?
        func open(_ host: HostDouble) async throws -> SpyderNativeWalletBackend {
            journal = try JSONEncoder().encode([SpyderKnownPeer(identity: host.remote, name: "alex")])
            let store = SpyderKnownPeerStore(load: { self.journal }, save: { self.journal = $0 })
            return try await SpyderNativeWalletBackend.open(channel: host.channel(), name: "owner.spyder",
                identity: host.own, evidence: [], snapshot: "fixture", signedLocal: Data("{}".utf8), peerStore: store) { name, identity in
                precondition(name == "alex" && identity == host.remote)
                self.calls += 1
                if self.calls == 1 && self.suspendFirstLookup {
                    await withCheckedContinuation { self.releaseLookup = $0 }
                } else if self.calls == 1 {
                    while self.paused { try await Task.sleep(for: .milliseconds(5)) }
                    throw SpyderMessengerCutoverPolicy.Failure.unavailable
                }
                return .init(signedBinding: Data("{}".utf8), addresses: ["/ip4/127.0.0.1/tcp/8000"])
            }
        }
    }

    @MainActor private static func wait(_ limit: Duration = .seconds(5), until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Restore stalled")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor private static func pendingDuringRestore() async throws {
        let host = HostDouble(), probe = RestoreProbe()
        probe.suspendFirstLookup = true
        let backend = try await probe.open(host)
        defer { backend.lock() }
        _ = try await backend.contacts()
        try await wait { probe.releaseLookup != nil }
        let request = SpyderMessageRequest(identity: host.remote, name: "alex", peer: "transport-remote",
                                          handle: "verified-handle", active: true)
        await host.setRequests([request])
        probe.releaseLookup?.resume()
        probe.releaseLookup = nil
        try await wait { backend.restorationStatus == .complete }
        let contacts = try await backend.contacts()
        let pending = try await backend.messageRequests()
        let hints = try SpyderKnownPeer.decode(probe.journal ?? Data(), owner: host.own)
        let trace = await host.commands
        precondition(contacts.isEmpty && hints.isEmpty && pending == [request])
        precondition(trace.contains("install_peer") && !trace.contains("resolve_request"))
        precondition(!trace.contains("history_local") && !trace.contains("ensure_session"))
        print("PASS late first request stays private across successful contact restoration")
    }

    @MainActor private static func lockedDuringLookup() async throws {
        let host = HostDouble(), probe = RestoreProbe()
        probe.suspendFirstLookup = true
        let backend = try await probe.open(host)
        let original = probe.journal
        let open = Task { @MainActor in
            _ = try await backend.prepareConversation(name: "alex", expectedIdentity: host.remote)
        }
        try await wait { probe.releaseLookup != nil }
        backend.lock()
        probe.releaseLookup?.resume()
        probe.releaseLookup = nil
        do { try await open.value; preconditionFailure("stale lookup opened a locked wallet") }
        catch SpyderMessengerCutoverPolicy.Failure.contextChanged {}
        let trace = await host.commands
        precondition(probe.journal == original && !trace.contains("install_peer") && !trace.contains("address"))
        print("PASS locking during an uncancellable lookup rejects the returning route")
    }

    @MainActor private static func pathHandoff() async throws {
        // No speculative network work while offline. An acknowledgement from
        // before a loss of connectivity cannot restart an old directory pass.
        let radio = HostDouble(), handoff = RestoreProbe()
        handoff.suspendFirstLookup = true
        let moving = try await handoff.open(radio)
        defer { moving.lock() }
        moving.updateNetworkPath(offline: true)
        _ = try await moving.contacts()
        moving.retryKnownContacts(immediately: true)
        do { try await moving.recoverNetwork(); preconditionFailure("Offline recovery") }
        catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        do { try await moving.wakeMailbox(); preconditionFailure("Offline mailbox wake") }
        catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let offlineTrace = await radio.commands
        precondition(!offlineTrace.contains("mailbox_wake"))
        precondition(!offlineTrace.contains("network_reconnected") && !offlineTrace.contains("message_requests"))
        moving.updateNetworkPath(offline: false)
        try await moving.wakeMailbox()
        let mailboxTrace = await radio.commands
        precondition(mailboxTrace == offlineTrace + ["mailbox_wake"])
        precondition(handoff.calls == 0)
        await radio.suspendRecovery(true)
        let oldWake = Task { try await moving.recoverNetwork() }
        try await radio.waitForRecovery()
        moving.updateNetworkPath(offline: true)
        moving.updateNetworkPath(offline: false)
        await radio.suspendRecovery(false)
        do { try await oldWake.value; preconditionFailure("Accepted stale wake") }
        catch is CancellationError {}
        precondition(handoff.calls == 0 && moving.restorationStatus == .partial(1))
        try await moving.recoverNetwork()
        try await wait { handoff.releaseLookup != nil }
        moving.updateNetworkPath(offline: true)
        moving.updateNetworkPath(offline: false)
        try await moving.recoverNetwork()
        precondition(handoff.calls == 1)
        handoff.releaseLookup?.resume()
        handoff.releaseLookup = nil
        try await wait { moving.restorationStatus == .complete }
        let handoffTrace = await radio.commands
        precondition(handoff.calls == 2 && handoffTrace.filter { $0 == "install_peer" }.count == 1)
        precondition(handoffTrace.filter { $0 == "network_reconnected" }.count == 3)
        precondition(!handoffTrace.contains("ensure_session") && !handoffTrace.contains(where: { $0.hasPrefix("send") }))
        print("PASS offline suppression, stale wake, interrupted directory lookup and single fresh route")
    }

    @MainActor private static func restoreAfterInterruption() async throws {
        // A network wake during a suspended lookup must survive the failure.
        let host = HostDouble(), probe = RestoreProbe()
        probe.paused = true
        let backend = try await probe.open(host)
        defer { backend.lock() }
        _ = try await backend.contacts()
        try await wait { probe.calls == 1 }
        try await backend.recoverNetwork()
        for _ in 0..<20 { backend.retryKnownContacts(immediately: true) }
        precondition(probe.calls == 1)
        probe.paused = false
        try await wait(.milliseconds(900)) { backend.restorationStatus == .complete }
        let restored = try await backend.contacts()
        let trace = await host.commands
        precondition(restored.map(\.id) == [host.remote] && probe.calls == 2)
        // Two initial snapshots, plus one admission check on the successful batch.
        precondition(trace.filter { $0 == "message_requests" }.count == 3 && !trace.contains("ensure_session"))

        // One new request appearing between passes must remain unaccepted.
        let sender = HostDouble(), retry = RestoreProbe()
        retry.paused = true
        let pending = try await retry.open(sender)
        defer { pending.lock() }
        _ = try await pending.contacts()
        try await wait { retry.calls == 1 }
        let incoming = SpyderMessageRequest(identity: sender.remote, name: "alex", peer: "transport-remote",
                                           handle: "verified-handle", active: true)
        await sender.setRequests([incoming])
        pending.retryKnownContacts(immediately: true)
        retry.paused = false
        try await wait { pending.restorationStatus == .complete }
        let requests = try await pending.messageRequests()
        let pendingTrace = await sender.commands
        precondition(requests == [incoming] && retry.calls == 1)
        precondition(!pendingTrace.contains("install_peer") && !pendingTrace.contains("resolve_request"))

        // A quiet inbox must recover without a revision, visibility event or
        // second contacts() call. Lock the old owner while backoff is armed.
        let oldHost = HostDouble(), old = RestoreProbe()
        let locked = try await old.open(oldHost)
        _ = try await locked.contacts()
        try await wait { locked.restorationStatus == .partial(1) }
        locked.lock()
        let nextHost = HostDouble(), next = RestoreProbe()
        let active = try await next.open(nextHost)
        defer { active.lock() }
        _ = try await active.contacts()
        try await wait { active.restorationStatus == .complete }
        let oldTrace = await oldHost.commands
        let freshContacts = try await active.contacts()
        precondition(old.calls == 1 && !oldTrace.contains("install_peer"))
        precondition(next.calls == 2 && freshContacts.map(\.id) == [nextHost.remote])
        print("PASS coalesced reconnect, pending request revalidation, quiet retry and lock cancellation")
    }

    @MainActor private static func revisionEvents() async throws {
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(5))
            preconditionFailure("Native revision subscription stalled")
        }
        defer { watchdog.cancel() }
        let host = HostDouble()
        let backend = try await make(host)
        let source = host.revisions
        precondition(source.subscriptions == 0)
        let first = backend.changes()
        let second = backend.changes()
        precondition(source.subscriptions == 1)
        var a = first.makeAsyncIterator(), b = second.makeAsyncIterator()
        let initialA: Void? = await a.next(), initialB: Void? = await b.next()
        precondition(initialA != nil && initialB != nil)
        // An idle subscription must survive the former polling interval
        // without a single bridge command.
        let before = await host.commands
        try await Task.sleep(for: .milliseconds(450))
        let after = await host.commands
        precondition(before == after)
        // A is fast, B does not read again until A saw the entire burst.
        // This tests the backend buffer independently of the source buffer.
        for revision in 1...128 {
            precondition(source.emit(UInt64(revision), on: 0))
            let update: Void? = await a.next()
            precondition(update != nil)
        }
        let burstB: Void? = await b.next()
        precondition(burstB != nil)
        // Cancel each subscription while waiting, then verify the surviving
        // consumer still receives events until it too disconnects.
        @MainActor func cancel(_ stream: AsyncStream<Void>) async {
            let reader = Task { @MainActor in
                var iterator = stream.makeAsyncIterator()
                let leftover: Void? = await iterator.next()
                precondition(leftover == nil)
            }
            await Task.yield()
            reader.cancel()
            await reader.value
        }
        await cancel(second)
        precondition(source.emit(129, on: 0))
        let surviving: Void? = await a.next()
        precondition(surviving != nil)
        await cancel(first)
        while source.emit(129, on: 0) { await Task.yield() }
        var resumed = backend.changes().makeAsyncIterator()
        precondition(source.subscriptions == 2)
        let snapshot: Void? = await resumed.next()
        precondition(snapshot != nil && source.emit(130, on: 1))
        let refreshed: Void? = await resumed.next()
        precondition(refreshed != nil)
        source.emit(131, on: 1)
        backend.lock()
        let end: Void? = await resumed.next()
        var locked = backend.changes().makeAsyncIterator()
        let denied: Void? = await locked.next()
        precondition(end == nil && denied == nil && source.subscriptions == 2)
        print("PASS native event fan-out, bounded burst, idle, resubscription and lock")
    }

    @MainActor private static func pilotRefresh() async throws {
        let host = HostDouble()
        let backend = try await make(host)
        defer { backend.lock() }
        let source = try SpyderIdentityProofSource(origin: URL(string: "https://pilot.invalid")!) { url, _ in
            if url.lastPathComponent == "snapshot" {
                return try JSONSerialization.data(withJSONObject: ["height":3, "proof_required":true, "snapshot":"snapshot-3"])
            }
            return Data(("proof-" + url.lastPathComponent).utf8)
        }
        try backend.maintainPilot(sources: [source], signed: Data("{}".utf8))
        let before = await host.commands
        try await backend.refreshPilotIfDue()
        let initial = await host.commands
        precondition(before == initial)
        try await backend.refreshPilotIfDue(force: true)
        let retained = await host.commands
        precondition(retained == initial + ["chain_height", "refresh_chain"])
        await host.setWrongOwner()
        do {
            try await backend.refreshPilotIfDue(force: true)
            preconditionFailure("changed owner restored")
        } catch {}
        let denied = await host.commands
        precondition(denied == retained + ["chain_height", "refresh_chain", "resolve"])
        print("PASS live proof refresh without transient disconnect and no reinstall for changed owner")
    }

    @MainActor private static func pilotPublication() async throws {
        let backend = try await make(HostDouble())
        let origin = URL(string: "https://pilot.invalid")!
        let body = Data("public binding".utf8)
        let (events, stream) = AsyncStream.makeStream(of: String.self)
        backend.publishPilotBinding(body, origin: origin) { url, sent in
            precondition(url.absoluteString == "https://pilot.invalid/v1/messenger/devices" && sent == body)
            stream.yield("start")
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
            } catch {
                stream.yield("cancel")
                throw error
            }
            preconditionFailure("publication survived wallet lock")
        }
        var state = events.makeAsyncIterator()
        let first = await state.next()
        precondition(first == "start")
        backend.lock()
        let last = await state.next()
        precondition(last == "cancel")
        backend.publishPilotBinding(body, origin: origin) { _, _ in
            preconditionFailure("publication scheduled while locked")
        }
        await Task.yield()
        stream.finish()
    }

    @MainActor static func main() async throws {
        try await pilotPublication()
        try await pilotRefresh()
        try await identityContinuity()
        try await withdrawnRequest()
        try await pendingDuringRestore()
        try await lockedDuringLookup()
        try await pathHandoff()
        try await restoreAfterInterruption()
        try await revisionEvents()
        try await inboxInvalidation()
        try await blockedReview()
        try await reconcileRequests()
        try await firstDraft()
        try await interruptedDraft()
        try await peerCapacity()
        try await firstIncoming()
        let mirrorHost = HostDouble()
        let mirrorBackend = try await SpyderNativeWalletBackend.open(channel: mirrorHost.channel(), name:"owner.spyder", identity:mirrorHost.own, evidence:[], snapshot:"fixture", signedLocal:Data("{}".utf8)) { _, _ in
            .init(signedBinding:Data("{\"reject\":true}".utf8), addresses:["/untrusted"], nextMirror: {
                .init(signedBinding:Data("{}".utf8), addresses:[])
            })
        }
        _ = try await mirrorBackend.connect(name:"alex",expectedIdentity:mirrorHost.remote)
        let mirrorTrace = await mirrorHost.commands
        precondition(mirrorTrace.filter { $0 == "install_peer" }.count == 2 && !mirrorTrace.contains("address"))
        mirrorBackend.lock()
        print("PASS native rejection falls back to next mirror without installing rejected addresses")
        let host = HostDouble(); let backend = try await make(host)
        let profile = try await backend.profile(); precondition(profile.id == host.own)
        let found = try await backend.search(prefix:"al"); precondition(found.count == 1 && found[0].username == "alex.spyder")
        do { _ = try await backend.connect(name:"alex",expectedIdentity:host.own); preconditionFailure() } catch {}
        let peer = try await backend.connect(name:"alex",expectedIdentity:host.remote); precondition(peer.id == host.remote)
        let privatePlan = Data("{\"peer\":\"transport-remote\"}".utf8)
        try await backend.importMailboxPlan(privatePlan, for:peer.id)
        do { try await backend.importMailboxPlan(Data("{\"peer\":\"wrong\"}".utf8), for:peer.id); preconditionFailure() } catch {}
        do { try await backend.importMailboxPlan(privatePlan, for:host.own); preconditionFailure() } catch {}
        let planTrace = await host.commands
        precondition(planTrace.filter { $0 == "import_mailbox_plan" }.count == 1)
        let history = try await backend.history(peer:peer.id); precondition(history.count == 2 && history[0].id == "in" && history[1].queued == true && history[1].delivered_at == nil)
        let summaries = try await backend.conversations(); precondition(summaries.count == 1 && summaries[0].last_message == nil && summaries[0].nativeLastMessage?.id == "out" && summaries[0].unread_count == 1)
        precondition(history[1].replyTo == "in" && history[1].editRevision == 1 && history[0].localReaction == "👍" && history[0].remoteReaction == "❤️" && history[0].localReactionRevision == 1)
        precondition(summaries[0].online && summaries[0].typing)
        try await backend.sendReply(peer:peer.id, text:"reply", reply:"in", clientID:"reply-id")
        try await backend.editMessage(peer:peer.id, target:"out", text:"edited", revision:2, clientID:"edit-id")
        try await backend.reactMessage(peer:peer.id, target:"in", emoji:"👍", revision:1, clientID:"react-id")
        try await backend.reactMessage(peer:peer.id, target:"in", emoji:nil, revision:1, clientID:"remove-id")
        let initial = try await backend.localState(peer:peer.id); precondition(!initial.pinned && initial.draft.isEmpty)
        precondition(initial.privacy?.blocked == false && initial.privacy?.share_read == true)
        let hiddenRead = try await backend.changeLocal(peer:peer.id, change:.shareRead(false)); precondition(hiddenRead.privacy?.share_read == false && hiddenRead.privacy?.share_activity == true)
        let hiddenActivity = try await backend.changeLocal(peer:peer.id, change:.shareActivity(false)); precondition(hiddenActivity.privacy?.share_activity == false && hiddenActivity.privacy?.share_read == false)
        let blocked = try await backend.changeLocal(peer:peer.id, change:.blockContact(true)); precondition(blocked.privacy?.blocked == true)
        let blockedSummaries = try await backend.conversations(); precondition(!blockedSummaries[0].online && !blockedSummaries[0].typing)
        do { _ = try await backend.changeLocal(peer:host.own, change:.blockContact(true)); preconditionFailure() } catch {}
        await host.omitPrivacy()
        do { _ = try await backend.changeLocal(peer:peer.id, change:.blockContact(false)); preconditionFailure() } catch {}
        await host.restorePrivacy()
        let unblocked = try await backend.changeLocal(peer:peer.id, change:.blockContact(false)); precondition(unblocked.privacy?.blocked == false && unblocked.privacy?.share_read == false)
        _ = try await backend.changeLocal(peer:peer.id, change:.shareRead(true))
        _ = try await backend.changeLocal(peer:peer.id, change:.shareActivity(true))
        print("PASS Block 07 privacy bridge: block/unblock, read and activity controls, peer scope, stale response rejection (test transport)")
        let favorite = try await backend.changeLocal(peer:peer.id, change:.favoriteContact(true)); precondition(favorite.favorite_contact == true && !favorite.pinned)
        let unfavorite = try await backend.changeLocal(peer:peer.id, change:.favoriteContact(false)); precondition(unfavorite.favorite_contact == false)
        let hiddenContact = try await backend.changeLocal(peer:peer.id, change:.hideContact(true)); precondition(hiddenContact.hidden_contact == true && !hiddenContact.archived)
        let restoredContact = try await backend.changeLocal(peer:peer.id, change:.hideContact(false)); precondition(restoredContact.hidden_contact == false)
        let pin = try await backend.changeLocal(peer:peer.id, change:.pin(true)); precondition(pin.pinned)
        let archive = try await backend.changeLocal(peer:peer.id, change:.archive(true)); precondition(archive.pinned && archive.archived)
        let pinned = try await backend.changeLocal(peer:peer.id, change:.pinMessage("in")); precondition(pinned.pinned_message == "in")
        let saved = try await backend.changeLocal(peer:peer.id, change:.draft("unsent", "in")); precondition(saved.draft == "unsent" && saved.draft_reply == "in")
        let restoredDraft = try await backend.localState(peer:peer.id); precondition(restoredDraft == saved)
        let clear = try await backend.changeLocal(peer:peer.id, change:.draft("", nil)); precondition(clear.draft.isEmpty && clear.draft_reply == nil)
        let unpin = try await backend.changeLocal(peer:peer.id, change:.pinMessage(nil)); precondition(unpin.pinned_message == nil)
        try await backend.hideMessage(peer:peer.id, id:"in")
        do { _ = try await backend.localState(peer:host.own); preconditionFailure("unverified peer accepted") } catch {}
        do { try await backend.sendReply(peer:host.own, text:"wrong", reply:"in", clientID:"reply-id"); preconditionFailure("unverified peer accepted") } catch {}
        print("PASS Block 03 bridge: reply, edit, reaction/removal, state, contact favorites/hide, archive, pin, draft, hide, activity, peer scope (test transport)")
        try await backend.markRead(peer:peer.id,ids:["in","out","unknown"])
        try await backend.send(peer:peer.id,text:"hello",clientID:"fixed-id")
        let payload = Data([0,1,255]); let mediaID = try await backend.sendAttachment(peer:peer.id, clientID:String(repeating:"a",count:32),kind:.document,filename:"test.bin",mime:"application/octet-stream",data:payload)
        precondition(mediaID == "media-id")
        let progress = try await backend.fetchAttachment(peer:peer.id,id:mediaID); precondition(progress.missing == 1 && progress.pending)
        let exported = try await backend.exportAttachment(peer:peer.id,id:mediaID,outgoing:true); precondition(exported.data == payload && exported.kind == .document)
        do { _ = try await backend.sendAttachment(peer:peer.id,clientID:"bad",kind:.document,filename:"test.bin",mime:"application/octet-stream",data:payload); preconditionFailure() } catch {}
        do { _ = try await backend.sendAttachment(peer:peer.id,clientID:String(repeating:"b",count:32),kind:.document,filename:"test.bin",mime:"application/octet-stream",data:Data(count:SpyderNativeAttachmentInfo.maxBytes+1)); preconditionFailure() } catch {}
        print("PASS attachment bridge: commit, fetch state, export bytes, invalid ID and size (test transport only)")
        let cap = SpyderNativeAttachmentInfo.maxBytes
        func permits(_ sizes: [Int]) -> Bool { SpyderNativeAttachmentInfo.validSelection(sizes,perFile:cap,maxCount:4,maxTotal:cap*2) }
        precondition(permits([cap,cap]) && permits([1,2,3,4]))
        precondition(!permits([]) && !permits([0]) && !permits([-1]) && !permits([cap+1]) && !permits([cap,cap,1]) && !permits([1,1,1,1,1]) && !permits([Int.max]))
        print("PASS attachment selection: per-file, total, count and overflow-safe bounds")
        let largeInfo = SpyderNativeAttachmentInfo(kind:"document",filename:"large.bin",mime:"application/octet-stream",bytes:1_048_576+3)
        var largePayload = Data(repeating:0xa5,count:1_048_576); largePayload.append(payload)
        let largeID = try await backend.sendAttachment(peer:peer.id,clientID:String(repeating:"c",count:32),kind:.document,filename:"large.bin",mime:"application/octet-stream",data:largePayload)
        let paged = try await backend.downloadAttachment(peer:peer.id,id:largeID,outgoing:true,info:largeInfo) { done,total in precondition(done == 33 && total == 33) }
        precondition(paged == largePayload)
        await host.corruptPage(true)
        do { _ = try await backend.downloadAttachment(peer:peer.id,id:largeID,outgoing:true,info:largeInfo) { _,_ in }; preconditionFailure("invalid cursor accepted") } catch {}
        await host.corruptPage(false)
        print("PASS paged native attachment export above 1 MiB, strict cursor and size bounds (test transport)")
        let info = SpyderNativeAttachmentInfo(kind:"document",filename:"test.bin",mime:"application/octet-stream",bytes:3)
        precondition(info.valid)
        for name in ["../unsafe", "a\\b", "a:b", ".", "..", "a\u{202e}b", String(repeating:"é",count:128)] {
            precondition(!SpyderNativeAttachmentInfo(kind:"document",filename:name,mime:"application/octet-stream",bytes:3).valid)
        }
        var updates: [Int] = []
        let downloaded = try await backend.downloadAttachment(peer:peer.id,id:mediaID,outgoing:false,info:info) { done,total in precondition(total == 1); updates.append(done) }
        precondition(downloaded == payload && updates == [0,0,1,1])
        let ownFile = try await backend.downloadAttachment(peer:peer.id,id:mediaID,outgoing:true,info:info) { _,_ in }
        precondition(ownFile == payload)
        await host.corruptMediaExport()
        do { _ = try await backend.downloadAttachment(peer:peer.id,id:mediaID,outgoing:true,info:info) { _,_ in }; preconditionFailure("corrupt export accepted") } catch {}
        await host.resetMediaExport()
        do { _ = try await backend.downloadAttachment(peer:host.own,id:mediaID,outgoing:true,info:info) { _,_ in }; preconditionFailure("wrong peer accepted") } catch {}
        do { _ = try await backend.downloadAttachment(peer:peer.id,id:mediaID,outgoing:true,info:info) { _,_ in throw CancellationError() }; preconditionFailure("cancel ignored") } catch is CancellationError {}
        await host.enableMediaHistory()
        let mediaRows = try await backend.history(peer:peer.id)
        precondition(mediaRows.first(where: { $0.id == mediaID })?.nativeAttachment == info)
        precondition(mediaRows.first(where: { $0.id == "invalid-media" })?.nativeAttachment == nil)
        print("PASS Block 04: metadata validation, progress, resume, local export, malformed file, peer isolation and cancellation (test transport)")

        await host.rejectCommit()
        do { try await backend.editMessage(peer:peer.id, target:"out", text:"edited", revision:2, clientID:"edit-id"); preconditionFailure("failed edit shown as committed") } catch {}
        do { try await backend.reactMessage(peer:peer.id, target:"in", emoji:nil, revision:1, clientID:"react-id"); preconditionFailure("failed reaction shown as committed") } catch {}
        do { try await backend.send(peer:peer.id,text:"hello",clientID:"fixed-id"); preconditionFailure() } catch {}
        let stream = backend.changes(); var iterator = stream.makeAsyncIterator(); let first: Void? = await iterator.next(); precondition(first != nil)
        try backend.register(expectedIdentity:host.own)
        await host.setBlockHistory()
        let pending = Task { try await backend.history(peer:peer.id) }
        try await Task.sleep(for:.milliseconds(20))
        SpyderMessengerCandidateRegistry.lock()
        do { _ = try await pending.value; preconditionFailure() } catch {}
        let next: Void? = await iterator.next(); precondition(next == nil)
        do { _ = try await backend.profile(); preconditionFailure() } catch {}
        let wrong = HostDouble(); await wrong.setWrongOwner()
        do { _ = try await make(wrong); preconditionFailure() } catch {}
        let didClose = await wrong.closed; precondition(didClose)
        // Startup obtains the local name from the verified native registry; the
        // proof source cannot choose an identity or a name.
        let automatic = HostDouble()
        let source = try SpyderIdentityProofSource(origin: URL(string: "https://proof.example")!) { _, _ in
            try JSONSerialization.data(withJSONObject: ["height":1,"snapshot":"fixture","proof_required":true])
        }
        let auto = try await SpyderNativeWalletBackend.openSynchronized(channel: automatic.channel(), name: nil,
            identity: automatic.own, sources: [source], signedLocal: Data("{}".utf8), signalKey: "aa") { _, _ in
                .init(signedBinding: Data("{}".utf8), addresses: ["/ip4/127.0.0.1/tcp/8000"])
            }
        let autoProfile = try await auto.profile(); precondition(autoProfile.username == "owner.spyder")
        let trace = await automatic.commands
        precondition(trace == ["chain_height", "update_chain", "own_name", "resolve", "install_local", "prepare_signal"])
        auto.lock()
        let mismatch = HostDouble(); await mismatch.setWrongOwner()
        do {
            _ = try await SpyderNativeWalletBackend.openSynchronized(channel: mismatch.channel(), name: nil,
                identity: mismatch.own, sources: [source], signedLocal: Data("{}".utf8), signalKey: "aa") { _, _ in
                    throw SpyderMessengerCutoverPolicy.Failure.unavailable
                }
            preconditionFailure("wrong owner accepted")
        } catch {}
        let mismatchClosed = await mismatch.closed; precondition(mismatchClosed)
        // Device-local hints require a verified binding and exact conversation handle.
        var persisted: Data?; var writes = 0; var failWrite = false
        let store = SpyderKnownPeerStore(load: { persisted }, save: { bytes in
            if failWrite { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            persisted = bytes; writes += 1
        })
        let firstHost = HostDouble(); let firstBackend = try await make(firstHost, store: store)
        failWrite = true
        do { _ = try await firstBackend.connect(name:"alex",expectedIdentity:firstHost.remote); preconditionFailure() } catch {}
        let empty = try await firstBackend.contacts(); precondition(empty.isEmpty && persisted == nil)
        failWrite = false
        _ = try await firstBackend.connect(name:"alex",expectedIdentity:firstHost.remote)
        precondition(writes == 1)
        firstBackend.lock()
        let restoredHost = HostDouble(); let restored = try await make(restoredHost, store:store)
        // Contacts arrive asynchronously without blocking initial startup.
        for _ in 0..<100 {
            if try await restored.contacts().count == 1 { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        let restoredContacts = try await restored.contacts()
        precondition(restoredContacts.map(\.id) == [restoredHost.remote] && writes == 1)
        let restoredHistory = try await restored.history(peer:restoredHost.remote); precondition(restoredHistory.count == 2)
        let restoredTrace = await restoredHost.commands
        precondition(restoredTrace.contains("install_peer") && restoredTrace.contains("conversation") && !restoredTrace.contains("ensure_session"))
        restored.lock()
        // A name now assigned to another identity cannot silently reconnect.
        let otherID = String(repeating:"c",count:64)
        persisted = try JSONEncoder().encode([SpyderKnownPeer(identity:otherID,name:"alex")])
        let reassignedHost = HostDouble(); let reassigned = try await make(reassignedHost,store:store)
        _ = try await reassigned.contacts()
        for _ in 0..<100 {
            if await reassignedHost.commands.filter({$0 == "resolve"}).count >= 2 { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        let rejectedContacts = try await reassigned.contacts(); precondition(rejectedContacts.isEmpty)
        let rejectedTrace = await reassignedHost.commands; precondition(!rejectedTrace.contains("install_peer"))
        reassigned.lock()
        let valid = SpyderKnownPeer(identity:firstHost.remote,name:"alex")
        for items in [[valid,valid], [.init(identity:firstHost.own,name:"alex")], [.init(identity:firstHost.remote,name:"Alex")], [.init(identity:"bad",name:"alex")]] {
            let bytes = try JSONEncoder().encode(items)
            do { _ = try SpyderKnownPeer.decode(bytes,owner:firstHost.own); preconditionFailure() } catch {}
        }
        persisted = Data("invalid".utf8)
        let corruptHost = HostDouble()
        do { _ = try await make(corruptHost,store:store); preconditionFailure() } catch {}
        let corruptClosed = await corruptHost.closed; precondition(corruptClosed)
        print("PASS contact hints: save failure, restart, revalidation, reassignment, invalid input, corrupt store (test transport/storage)")
        // The legacy response must never be able to supply a native preview.
        let legacy = """
        {"peer":{"id":"p","name":"p"},"preferences":{"muted":false,"hidden":false},"unread_count":0,"online":false,"typing":false,"nativeLastMessage":{"id":"forged"}}
        """
        let decoded = try JSONDecoder().decode(SpyderConversationSummary.self,from:Data(legacy.utf8)); precondition(decoded.nativeLastMessage == nil)
        print("PASS native Wallet provider: verified mapping, commit, pagination, receipts, stale response, lifecycle, legacy injection (test transport only)")
    }
}
