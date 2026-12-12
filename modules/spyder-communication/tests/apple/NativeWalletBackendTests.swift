import Foundation

private actor HostDouble {
    let own = String(repeating: "a", count: 64), remote = String(repeating: "b", count: 64)
    var commands: [String] = []; var closed = false; var committed = true; var wrongOwner = false; var blockHistory = false
    var mediaFetches = 0; var mediaHistory = false; var badMediaExport = false
    var badPage = false
    func corruptPage(_ value: Bool) { badPage = value }

    func enableMediaHistory() { mediaHistory = true }
    func corruptMediaExport() { badMediaExport = true }
    func resetMediaExport() { badMediaExport = false }
    var blocked = false; var shareRead = true; var shareActivity = true
    var stalePrivacyResponse = false
    func omitPrivacy() { stalePrivacyResponse = true }
    func restorePrivacy() { stalePrivacyResponse = false }
    var favoriteContact = false
    var hiddenContact = false
    var pinned = false; var archived = false; var pinnedMessage: String?; var draft = ""; var draftReply: String?
    func rejectCommit() { committed = false }
    func setWrongOwner() { wrongOwner = true }
    func setBlockHistory() { blockHistory = true }
    func close() { closed = true }
    func command(_ data: Data) async throws -> Data {
        guard !closed, let p = try JSONSerialization.jsonObject(with: data) as? [String: Any], let op = p["op"] as? String else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        commands.append(op)
        let value: Any
        switch op {
        case "own_name": value = "owner.spyder"
        case "chain_height": value = 1
        case "resolve": value = p["name"] as? String == "owner" && !wrongOwner ? own : remote
        case "search": value = [["name":"alex", "record":["identity_id":remote, "retired_at":NSNull()]], ["name":"alex-old", "record":["identity_id":remote, "retired_at":1]]]
        case "install_peer":
            if (p["signed"] as? [String: Any])?["reject"] as? Bool == true {
                return try JSONSerialization.data(withJSONObject: ["ok":false,"error":"command rejected"])
            }
            value = "transport-remote"
        case "ensure_session": precondition(p["peer"] as? String == "transport-remote" && p["local_name"] as? String == "owner"); value = "ready"
        case "conversation": value = "verified-handle"
        case "send":
            precondition(p["peer"] as? String == "transport-remote")
            if p["reply_to"] != nil { precondition(p["reply_to"] as? String == "in" && p["client_id"] as? String == "reply-id") }
            value = ["id":"sent-id", "committed":committed]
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
                case "draft": draft = change["text"] as? String ?? ""; draftReply = change["reply"] as? String
                default: preconditionFailure("invalid local mutation")
                }
            }
            var state: [String: Any] = ["favorite_contact":favoriteContact, "hidden_contact":hiddenContact, "pinned":pinned, "archived":archived, "pinned_message":pinnedMessage.map { $0 as Any } ?? NSNull(), "draft":draft, "draft_reply":draftReply.map { $0 as Any } ?? NSNull()]
            if !stalePrivacyResponse { state["privacy"] = ["blocked":blocked,"muted":false,"share_read":shareRead,"share_activity":shareActivity] }
            value = state
        case "hide_message":
            precondition(p["handle"] as? String == "verified-handle" && p["id"] as? String == "in"); value = NSNull()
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
            if p["before"] != nil { value = ["items":[], "next":NSNull()] }
            else if mediaHistory { value = ["items":[["id":"media-id", "outgoing":false, "text":"", "created_ms":3000, "status":"delivered", "local_read":false, "has_attachment":true, "attachment_info":["kind":"document", "filename":"test.bin", "mime":"application/octet-stream", "bytes":3]], ["id":"invalid-media", "outgoing":false, "text":"", "created_ms":2000, "status":"delivered", "local_read":false, "has_attachment":true, "attachment_info":["kind":"document", "filename":"../unsafe", "mime":"application/octet-stream", "bytes":3]]], "next":NSNull()] }
            else { value = ["items":[["id":"out", "outgoing":true, "text":"queued", "created_ms":2000, "status":"queued", "local_read":false, "has_attachment":false, "reply_to":"in", "edit_revision":1], ["id":"in", "outgoing":false, "text":"hello", "created_ms":1000, "status":"delivered", "local_read":false, "has_attachment":false, "local_reaction":"👍", "remote_reaction":"❤️", "local_reaction_revision":1]], "next":1] }
        case "import_mailbox_plan":
            precondition((p["plan"] as? [String: Any])?["peer"] as? String == "transport-remote"); value = NSNull()
        case "mark_read": precondition(p["id"] as? String == "in"); value = NSNull()
        case "changes": value = 1
        case "update_chain", "prepare_signal", "install_local", "address", "establish", "presence", "typing": value = NSNull()
        default: throw SpyderMessengerCutoverPolicy.Failure.unsupported
        }
        return try JSONSerialization.data(withJSONObject: ["ok":true, "value":value])
    }
    func channel() -> SpyderNativeCommandChannel { .init(command: { try await self.command($0) }, close: { await self.close() }) }
}
@main struct NativeWalletBackendTests {
    @MainActor private static func make(_ host: HostDouble, store: SpyderKnownPeerStore? = nil) async throws -> SpyderNativeWalletBackend {
        try await SpyderNativeWalletBackend.open(channel: host.channel(), name:"owner.spyder", identity:host.own, evidence:[], snapshot:"fixture", signedLocal:Data("{}".utf8), peerStore:store) { _, _ in
            .init(signedBinding:Data("{}".utf8), addresses:["/ip4/127.0.0.1/tcp/8000"])
        }
    }
    @MainActor static func main() async throws {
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
        // Device-local hints persist only after verified binding and session.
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
        precondition(restoredTrace.contains("install_peer") && restoredTrace.contains("ensure_session"))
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
