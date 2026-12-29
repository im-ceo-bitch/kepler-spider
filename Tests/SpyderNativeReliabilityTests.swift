import Foundation
import XCTest
@testable import Console

// Exercises the real Swift adapter with deterministic local command replies.
// No credentials, deployment, network access or production fallback.
private actor SpyderLocalJournalFixture {
    enum Failure: Error { case unexpected, unavailable }
    private(set) var receipts: [String] = []
    private(set) var presences: [String] = []
    private(set) var pages = 0
    private var draft = ""
    private var reply: String?
    private var draftID: String?
    private var writesAllowed = true
    private(set) var sent: [[String: String]] = []
    let own = String(repeating: "a", count: 64)
    let first = String(repeating: "b", count: 64)
    let second = String(repeating: "c", count: 64)

    func refuseWrites() { writesAllowed = false }
    func savedDraft() -> String { draft }

    func command(_ data: Data) throws -> Data {
        guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = request["op"] as? String else { throw Failure.unexpected }
        let value: Any
        switch op {
        case "update_chain", "install_local": value = NSNull()
        case "resolve":
            switch request["name"] as? String {
            case "owner": value = own
            case "alex": value = first
            case "sam": value = second
            default: throw Failure.unexpected
            }
        case "install_peer": value = request["name"] as? String == "alex" ? "p1" : "p2"
        case "inbox_stamps":
            guard let targets = request["targets"] as? [[String:String]] else { throw Failure.unexpected }
            value = targets.map { ["handle":$0["handle"] ?? "", "version":1, "muted":false,
                                   "online":false, "typing":false] as [String:Any] }
        case "message_requests": value = [String]()
        case "ensure_session": value = "ready"
        case "conversation": value = "thread-" + (request["peer"] as? String ?? "")
        case "composer_draft":
            guard writesAllowed, let handle = request["handle"] as? String, let client = request["client_id"] as? String,
                  request["check_only"] as? Bool == false, let text = request["text"] as? String else { throw Failure.unavailable }
            draft = text
            reply = request["reply_to"] as? String
            draftID = client
            let state: [String: Any] = ["pinned":false,"archived":false,"draft":draft,"draft_client_id":client,
                "draft_reply":reply.map { $0 as Any } ?? NSNull(),
                "privacy":["blocked":false, "muted":false, "share_read":false, "share_activity":false]]
            value = ["handle":handle, "state":state] as [String:Any]
        case "change_local_chat", "local_chat_state":
            if op == "change_local_chat" {
                guard writesAllowed, let change = request["change"] as? [String: Any],
                      change["kind"] as? String == "draft", let text = change["text"] as? String else {
                    throw Failure.unavailable
                }
                draft = text
                reply = change["reply"] as? String
            }
            value = ["pinned":false, "archived":false, "draft":draft, "draft_reply":reply.map { $0 as Any } ?? NSNull(),
                     "privacy":["blocked":false, "muted":false, "share_read":false, "share_activity":false]] as [String: Any]
        case "send":
            guard let text = request["text"] as? String, text == draft,
                  let client = request["client_id"] as? String, request["reply_to"] as? String == reply else {
                throw Failure.unexpected
            }
            sent.append(["text":text, "client":client, "reply":reply ?? ""])
            guard client == draftID, request["composer_handle"] as? String == "thread-p1" else { throw Failure.unexpected }
            draft = ""; draftID = nil; reply = nil
            value = ["committed":true, "id":String(repeating: "e", count: 32)] as [String: Any]
        case "history_local":
            pages += 1
            if request["before"] != nil {
                value = ["items": [], "next": NSNull()] as [String: Any]
            } else {
                let row: [String: Any] = [
                    "id": "incoming", "outgoing": false, "text": "Проверка", "created_ms": 100,
                    "status": "delivered", "local_read": false, "has_attachment": false
                ]
                let sent: [String: Any] = [
                    "id": "outgoing", "outgoing": true, "text": "Отправка", "created_ms": 101,
                    "status": "queued", "local_read": false, "has_attachment": false
                ]
                value = ["items": [sent, row, row], "next": 2] as [String: Any]
            }
        case "mark_read":
            guard let id = request["id"] as? String else { throw Failure.unexpected }
            receipts.append(id)
            value = NSNull()
        case "presence":
            guard let peer = request["peer"] as? String else { throw Failure.unexpected }
            presences.append(peer)
            if presences.count == 1 { throw Failure.unavailable }
            value = NSNull()
        default: throw Failure.unexpected
        }
        return try JSONSerialization.data(withJSONObject: ["ok": true, "value": value])
    }
}

final class SpyderNativeReliabilityTests: XCTestCase {
    @MainActor private func backend(_ fixture: SpyderLocalJournalFixture) async throws -> SpyderNativeWalletBackend {
        let channel = SpyderNativeCommandChannel(command: { try await fixture.command($0) }, close: {})
        let result = try await SpyderNativeWalletBackend.open(
            channel: channel, name: "owner", identity: fixture.own, evidence: [],
            snapshot: "local-fixture", signedLocal: Data("{}".utf8)
        ) { _, _ in SpyderNativePeerPlan(signedBinding: Data("{}".utf8), addresses: []) }
        _ = try await result.connect(name: "alex", expectedIdentity: fixture.first)
        return result
    }

    func testNewerReadInvalidatesOnlyTheSameScope() {
        var loads = SpyderNativeLoadOrder()
        let initial = loads.begin(.history("a"))
        let other = loads.begin(.history("b"))
        let inbox = loads.begin(.inbox)
        let delayed = loads.begin(.draft("a"))
        let sent = loads.begin(.draft("a"))
        XCTAssertFalse(loads.owns(delayed, .draft("a")))
        XCTAssertTrue(loads.owns(sent, .draft("a")))
        let expanded = loads.begin(.history("a"))
        XCTAssertFalse(loads.owns(initial, .history("a")))
        XCTAssertTrue(loads.owns(other, .history("b")))
        XCTAssertTrue(loads.owns(expanded, .history("a")))
        XCTAssertTrue(loads.owns(inbox, .inbox))
        loads = SpyderNativeLoadOrder()
        XCTAssertFalse(loads.owns(expanded, .history("a")))
        XCTAssertFalse(loads.owns(inbox, .inbox))
    }

    func testMissingReceiptIsRetriedAndOnePeerCannotSuppressAnother() {
        var ledger = SpyderNativeReadLedger()
        let ids: Set<String> = ["1", "2"]
        XCTAssertEqual(ledger.begin(peer: "a", ids: ids), ids)
        XCTAssertTrue(ledger.begin(peer: "a", ids: ids).isEmpty)
        XCTAssertEqual(ledger.begin(peer: "b", ids: ids), ids)
        ledger.finish(peer: "a", requested: ids, committed: ["1", "unknown"])
        XCTAssertEqual(ledger.begin(peer: "a", ids: ["1", "2", "unknown"]), ["2", "unknown"])
        XCTAssertTrue(ledger.begin(peer: "b", ids: ids).isEmpty)
        ledger.finish(peer: "b", requested: ids, committed: [])
        XCTAssertEqual(ledger.begin(peer: "b", ids: ids), ids)
    }

    @MainActor func testOnlyConfirmedIncomingRowsAndShortReadScan() async throws {
        let journal = SpyderLocalJournalFixture()
        let provider = try await backend(journal)
        defer { provider.lock() }
        let ids = try await provider.markReadConfirmed(peer: journal.first, ids: ["incoming"]) { true }
        let pages = await journal.pages
        XCTAssertEqual(pages, 1)
        XCTAssertEqual(ids, ["incoming"])
        let absent = try await provider.markReadConfirmed(peer: journal.first, ids: ["unknown", "outgoing"]) { true }
        XCTAssertTrue(absent.isEmpty)
        var authorizations = 0
        let revoked = try await provider.markReadConfirmed(peer: journal.first, ids: ["incoming"]) {
            authorizations += 1
            return authorizations == 1
        }
        XCTAssertTrue(revoked.isEmpty)
        let commands = await journal.receipts
        XCTAssertEqual(commands, ["incoming"])
    }

    @MainActor func testHistoryDedupSearchAndQueuedState() async throws {
        let journal = SpyderLocalJournalFixture()
        let provider = try await backend(journal)
        defer { provider.lock() }
        let history = try await provider.history(peer: journal.first)
        XCTAssertEqual(history.map(\.id), ["incoming", "outgoing"])
        XCTAssertEqual(history.last?.queued, true)
        XCTAssertNil(history.last?.delivered_at)
        XCTAssertNil(history.last?.read_at)
        let matches = try await provider.recentMatches(peer: journal.first, term: "проВЕРка")
        XCTAssertEqual(matches.map(\.id), ["incoming"])
        XCTAssertFalse(provider.canLoadOlder(peer: journal.first))
    }

    @MainActor func testSinglePresenceRejectionDoesNotStarveAnotherContact() async throws {
        let journal = SpyderLocalJournalFixture()
        let provider = try await backend(journal)
        defer { provider.lock() }
        _ = try await provider.connect(name: "sam", expectedIdentity: journal.second)
        do {
            try await provider.presence(active: true)
            XCTFail("Expected a partial failure")
        } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        let attempts = await journal.presences
        XCTAssertEqual(Set(attempts), ["p1", "p2"])
        XCTAssertEqual(attempts.count, 2)
    }

    @MainActor func testFinalDraftPrecedesCommitAndKeepsReplyAndRetryID() async throws {
        let journal = SpyderLocalJournalFixture()
        let provider = try await backend(journal)
        defer { provider.lock() }
        var persisted = false
        let state = try await provider.sendComposerDraft(peer: journal.first, text: "  Привет!\n",
            reply: "ref", clientID: "12345678-1234-1234-1234-123456789abc", authorized: { true },
            saved: { persisted = $0.draft == "Привет!" && $0.draft_reply == "ref" })
        let sent = await journal.sent
        let stored = await journal.savedDraft()
        XCTAssertTrue(persisted)
        XCTAssertEqual(sent, [["text":"Привет!", "client":"12345678-1234-1234-1234-123456789abc", "reply":"ref"]])
        XCTAssertEqual(stored, "")
        XCTAssertEqual(state?.draft, "")
        XCTAssertNil(state?.draft_reply)
    }

    @MainActor func testStaleEpochOrRejectedDraftNeverCallsSend() async throws {
        let journal = SpyderLocalJournalFixture()
        let provider = try await backend(journal)
        defer { provider.lock() }
        var checks = 0
        do {
            _ = try await provider.sendComposerDraft(peer: journal.first, text: "first", reply: nil, clientID: UUID().uuidString.lowercased(),
                authorized: { checks += 1; return checks == 1 }, saved: { _ in XCTFail("Published stale draft") })
            XCTFail("Stale session accepted")
        } catch SpyderMessengerCutoverPolicy.Failure.contextChanged {}
        await journal.refuseWrites()
        do {
            _ = try await provider.sendComposerDraft(peer: journal.first, text: "second", reply: nil, clientID: UUID().uuidString.lowercased(),
                authorized: { true }, saved: { _ in XCTFail("Published failed draft") })
            XCTFail("Failed write accepted")
        } catch SpyderLocalJournalFixture.Failure.unavailable {}
        let sent = await journal.sent
        XCTAssertTrue(sent.isEmpty)
    }

    func testAttachmentEncodingAndStrictDecoding() async throws {
        let payload = Data((0...255).map { UInt8($0) })
        let request = try await SpyderNativeWalletBackend.attachmentRequest(
            transport: "transport", clientID: String(repeating: "f", count: 32),
            kind: "document", filename: "sample.bin", mime: "application/octet-stream",
            data: payload, caption: nil
        )
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(body["op"] as? String, "send_attachment")
        XCTAssertNil(body["caption"])
        let hex = try XCTUnwrap(body["data_hex"] as? String)
        XCTAssertEqual(hex.utf8.count, payload.count * 2)
        XCTAssertTrue(hex.hasPrefix("00010203"))
        XCTAssertTrue(hex.hasSuffix("fcfdfeff"))
        let decoded = try await SpyderNativeWalletBackend.decodeAttachmentHex(hex)
        XCTAssertEqual(decoded, payload)
        for invalid in ["", "00a", "A1", "zz", String(repeating: "00", count: 1_048_577)] {
            do {
                _ = try await SpyderNativeWalletBackend.decodeAttachmentHex(invalid)
                XCTFail("Malformed attachment bytes accepted")
            } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        }
    }

    #if SPYDER_MESSENGER_V2
    func testMirrorRetryRequiresExplicitNativePeerRejection() {
        let install = Data(#"{"op":"install_peer"}"#.utf8)
        let send = Data(#"{"op":"send"}"#.utf8)
        let denial = Data(#"{"ok":false,"error":"command rejected"}"#.utf8)
        XCTAssertTrue(SpyderNativeHost.isRejectedPeerInstall(request: install, response: denial))
        XCTAssertFalse(SpyderNativeHost.isRejectedPeerInstall(request: send, response: denial))
        for response in [
            #"{"ok":true,"error":"command rejected"}"#, #"{"ok":0,"error":"command rejected"}"#,
            #"{"ok":false,"error":"invalid command"}"#, #"{"ok":false,"error":"command rejected","value":null}"#,
            "timeout", ""
        ] {
            XCTAssertFalse(SpyderNativeHost.isRejectedPeerInstall(request: install, response: Data(response.utf8)))
        }
    }
    #endif
}
