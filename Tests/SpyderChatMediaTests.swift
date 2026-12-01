import XCTest
@testable import Console

final class SpyderChatMediaTests: XCTestCase {
    func testAttachmentRoundTripAndTamperRejection() throws {
        let plain = Data("protected voice sample".utf8)
        let (descriptor, cipher) = try SpyderChatAttachment.prepare(plain, kind: .audio, name: "voice.m4a")
        XCTAssertEqual(try descriptor.open(cipher), plain)
        XCTAssertEqual(SpyderChatAttachment.decode(try XCTUnwrap(descriptor.payload)), descriptor)
        XCTAssertNotEqual(cipher, plain)
        var corrupted = cipher; corrupted[corrupted.startIndex] ^= 1
        XCTAssertThrowsError(try descriptor.open(corrupted))
        let changed = SpyderChatAttachment(id: descriptor.id, kind: .document, name: descriptor.name, count: descriptor.count, key: descriptor.key)
        XCTAssertThrowsError(try changed.open(cipher))
        XCTAssertThrowsError(try SpyderChatAttachment.prepare(Data(), kind: .document, name: "empty"))
        XCTAssertThrowsError(try SpyderChatAttachment.prepare(plain, kind: .document, name: "../file"))
    }
    func testReactionUsesVerifiedMessageAndOwner() throws {
        let id = UUID().uuidString.lowercased()
        let base = SpyderServerMessage(id: id, client_id: UUID().uuidString, sender_id: "a", recipient_id: "b", text: "hello", created_at: "")
        func event(_ sender: String, _ emoji: String?, verified: Bool = true) throws -> SpyderServerMessage {
            let text = try XCTUnwrap(SpyderChatReaction(target: id, emoji: emoji).payload)
            return SpyderServerMessage(id: UUID().uuidString, client_id: UUID().uuidString, sender_id: sender, recipient_id: sender == "a" ? "b" : "a", text: text, created_at: "", verified: verified)
        }
        let state = SpyderChatReaction.state([base, try event("a", "👍"), try event("b", "❤️"), try event("a", nil), try event("b", "😂", verified: false)])
        XCTAssertEqual(state[id], ["b": "❤️"])
        XCTAssertTrue(SpyderChatReaction.state([try event("b", "❤️")]).isEmpty)
        XCTAssertNil(SpyderChatReaction(target: id, emoji: "unsupported").payload)
    }
}
