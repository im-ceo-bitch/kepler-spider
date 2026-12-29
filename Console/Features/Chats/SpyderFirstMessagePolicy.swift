import Foundation

/// Intent exists only while this particular composer remains visible. The
/// journal owns the draft. Neither a relaunch nor a retry can resurrect a tap.
struct SpyderFirstSendIntent: Equatable {
    let owner: String
    let peer: String
    let epoch: Int
    let text: String
    let reply: String?

    func matches(owner: String?, peer: String, epoch: Int?, text: String, reply: String?, visible: Bool) -> Bool {
        visible && !self.owner.isEmpty && !self.peer.isEmpty && self.peer != self.owner &&
        self.owner == owner && self.peer == peer && self.epoch == epoch && self.reply == reply &&
        self.text.utf8.elementsEqual(text.utf8)
    }
}

/// Deliberately cannot represent message content, attachments, contact books,
/// sender keys, routing metadata or a reporter-provided free-form payload.
enum SpyderReportReason: String, CaseIterable {
    case spam, impersonation, harassment, other
    func summary(for target: SpyderIdentityInvite) -> String {
        "Spyder / report\nReason: " + rawValue + "\nName: " + target.name + "\nPublic ID: " + target.identity
    }

    static func moderator(configured: String?, owner: String, target: String) -> SpyderIdentityInvite? {
        guard let configured, let contact = SpyderIdentityInvite.parse(configured),
              contact.identity != owner, contact.identity != target,
              !contact.identity.allSatisfy({ $0 == "0" }) else { return nil }
        return contact
    }
}
