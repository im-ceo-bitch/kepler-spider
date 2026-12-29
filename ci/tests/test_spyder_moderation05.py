"""Build and exercise production report/preview policy. No Apple SDK required."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHATS = ROOT / "Console/Features/Chats"


class ConversationSafety(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift unavailable")
    def test_subject_scope_and_inert_preview(self):
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp) / "main.swift"
            main.write_text(r'''import Foundation
let owner = String(repeating: "a", count: 64)
let other = String(repeating: "b", count: 64)
let peer = String(repeating: "1", count: 64)
let zeros = String(repeating: "0", count: 64)
let selected = SpyderReportSubject(name: "anna", identity: peer, owner: owner, epoch: 9)!
precondition(selected.matches(owner: owner, epoch: 9, name: "anna.spyder", identity: peer))
precondition(!selected.matches(owner: owner, epoch: 10, name: "anna", identity: peer))
precondition(!selected.matches(owner: nil, epoch: 9, name: "anna", identity: peer))
precondition(!selected.matches(owner: other, epoch: 9, name: "anna", identity: peer))
precondition(!selected.matches(owner: owner, epoch: nil, name: "anna", identity: peer))
precondition(!selected.matches(owner: owner, epoch: 9, name: "anna", identity: other))
precondition(!selected.matches(owner: owner, epoch: 9, name: "anita", identity: peer))
for bad in ["", owner, zeros, owner + "f", other.uppercased(), String(other.dropFirst())] {
    precondition(SpyderReportSubject(name: "anna", identity: bad, owner: owner, epoch: 9) == nil)
}
for bad in ["", peer, zeros, owner + "f", other.uppercased(), String(other.dropFirst())] {
    precondition(SpyderReportSubject(name: "anna", identity: peer, owner: bad, epoch: 9) == nil)
}
for bad in ["", "https://example.org", "anna&message=something", "anna\nText", "an\u{202e}na", "xn--admin"] {
    precondition(SpyderReportSubject(name: bad, identity: peer, owner: owner, epoch: 9) == nil)
}
let format = SpyderRequestPreview.text
precondition(format(" \u{202e} \t\n \u{200B}") == "")
precondition(format("\tHi\n \r\u{200f}there  ") == "Hi there")
precondition(format("a\u{202e}b\u{2066}c\u{0}d") == "a b c d")
precondition(format("👨‍👩‍👦 O‘zbekcha Привет سلام") == "👨‍👩‍👦 O‘zbekcha Привет سلام")
precondition(format("a" + String(repeating: "\u{0301}", count: 4096)).unicodeScalars.count <= 7)
precondition(format(String(repeating: "a", count: 9000)).count == 500)
precondition(format("https://example.com") == "https://example.com")
''')
            exe = Path(tmp) / "safety"
            for language in ("5", "6"):
                subprocess.run(["swiftc", "-j", "1", "-warnings-as-errors", "-swift-version", language,
                                ROOT / "Console/ChatLive/SpyderMessengerCutoverPolicy.swift",
                                CHATS / "SpyderInviteLink.swift", CHATS / "SpyderModerationPolicy.swift",
                                main, "-o", exe], cwd=ROOT, check=True, timeout=90)
                subprocess.run([exe], cwd=tmp, check=True, timeout=10)

    def test_request_reveal_is_explicit_and_scoped(self):
        source = (CHATS / "SpyderMessageRequestsView.swift").read_text()
        self.assertEqual(source.count("reveal = UUID()"), 1)
        self.assertIn("@State private var reveal: UUID?", source)
        self.assertLess(source.index("let attempt = reveal"), source.index("chat.previewMessageRequest"))
        self.assertIn("selection == request, reveal == attempt", source)
        self.assertIn("SpyderRequestPreview.text(excerpt.0)", source)
        self.assertIn("else { conceal() }", source)
        self.assertIn(".onDisappear { conceal() }", source)
        for unwanted in ["AsyncImage", "openURL", "AttributedString", "markRead("]:
            self.assertNotIn(unwanted, source)

    def test_both_routes_reach_the_same_review_screen(self):
        requests = (CHATS / "SpyderMessageRequestsView.swift").read_text()
        profile = (ROOT / "Console/Features/SpyderID/SpyderUnifiedIdentityView.swift").read_text()
        detail = (CHATS / "ChatDetailView.swift").read_text()
        self.assertIn("SpyderReportView(subject: subject, ticket: ticket, request: request)", requests)
        self.assertIn("SpyderReportView(subject: subject, ticket: ticket, request: nil)", profile)
        self.assertIn("SpiderContactPrivacyControls(peer: contact.id, expectedEpoch: runtimeEpoch)", detail)
        self.assertIn("if phase == .background { showingProfile = false }", detail)
        for key in ["contact.report", "contact.block", "contact.unblock"]:
            self.assertIn(f'accessibilityIdentifier("{key}")', profile)
        report = (CHATS / "SpyderReportView.swift").read_text()
        self.assertIn("chat.messageRequests.contains(request)", report)
        self.assertIn("chat.isCandidateReady(for: ticket)", report)
        self.assertIn("job == nil, receipt == nil", report)
        self.assertIn("active: { current }", report)
        self.assertIn("reason: selected.rawValue", report)
        self.assertIn("target: subject.target.identity", report)
        self.assertIn("ShareLink(item: summary)", report)
        signed = report.split("let value = try await SpyderCaseService.report", 1)[1].split("#endif", 1)[0]
        self.assertIn("receipt = (value.id, value.localizedState)", signed)
        for unwanted in ["summary", "target.name", "messageByPeer", "attachment", "retry.identifier", "sendMessage"]:
            self.assertNotIn(unwanted, signed)
        for unwanted in ["previewMessageRequest", "resolveMessageRequest", "messageByPeer", "markRead(", "try? await"]:
            self.assertNotIn(unwanted, report)


if __name__ == "__main__":
    unittest.main()
