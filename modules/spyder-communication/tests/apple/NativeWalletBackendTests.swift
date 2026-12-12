import Foundation

private actor HostDouble {
    let own = String(repeating: "a", count: 64), remote = String(repeating: "b", count: 64)
    var commands: [String] = []; var closed = false; var committed = true; var wrongOwner = false; var blockHistory = false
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
        case "install_peer": value = "transport-remote"
        case "ensure_session": precondition(p["peer"] as? String == "transport-remote" && p["local_name"] as? String == "owner"); value = "ready"
        case "conversation": value = "verified-handle"
        case "send": precondition(p["peer"] as? String == "transport-remote"); value = ["id":"sent-id", "committed":committed]
        case "send_attachment":
            precondition(p["peer"] as? String == "transport-remote" && p["data_hex"] as? String == "0001ff" && p["kind"] as? String == "document")
            value = ["id":"media-id", "committed":committed]
        case "fetch_attachment": value = ["missing":1,"pending":true]
        case "export_attachment": value = ["filename":"test.bin","mime":"application/octet-stream","kind":"document","data_hex":"0001ff"]
        case "history_local":
            precondition(p["handle"] as? String == "verified-handle")
            if blockHistory { try await Task.sleep(for: .milliseconds(100)) }
            if p["before"] != nil { value = ["items":[], "next":NSNull()] }
            else { value = ["items":[["id":"out", "outgoing":true, "text":"queued", "created_ms":2000, "status":"queued", "local_read":false, "has_attachment":false], ["id":"in", "outgoing":false, "text":"hello", "created_ms":1000, "status":"delivered", "local_read":false, "has_attachment":false]], "next":1] }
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
        try await backend.markRead(peer:peer.id,ids:["in","out","unknown"])
        try await backend.send(peer:peer.id,text:"hello",clientID:"fixed-id")
        let payload = Data([0,1,255]); let mediaID = try await backend.sendAttachment(peer:peer.id, clientID:String(repeating:"a",count:32),kind:.document,filename:"test.bin",mime:"application/octet-stream",data:payload)
        precondition(mediaID == "media-id")
        let progress = try await backend.fetchAttachment(peer:peer.id,id:mediaID); precondition(progress.missing == 1 && progress.pending)
        let exported = try await backend.exportAttachment(peer:peer.id,id:mediaID,outgoing:true); precondition(exported.data == payload && exported.kind == .document)
        do { _ = try await backend.sendAttachment(peer:peer.id,clientID:"bad",kind:.document,filename:"test.bin",mime:"application/octet-stream",data:payload); preconditionFailure() } catch {}
        do { _ = try await backend.sendAttachment(peer:peer.id,clientID:String(repeating:"b",count:32),kind:.document,filename:"test.bin",mime:"application/octet-stream",data:Data(count:1_048_577)); preconditionFailure() } catch {}
        print("PASS attachment bridge: commit, fetch state, export bytes, invalid ID and size (test transport only)")
        await host.rejectCommit()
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
