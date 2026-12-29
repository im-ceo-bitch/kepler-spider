"""Portable timeline decisions and UI wiring. Apple platform checks are separate."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHATS = ROOT / "Console/Features/Chats"


class TimelineTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable")
    def test_reader_and_reply_policy(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "timeline"
            for language in ("5", "6"):
                subprocess.run(["swiftc", "-j", "1", "-warnings-as-errors", "-swift-version", language,
                                CHATS / "SpyderConversationPolicy.swift", CHATS / "SpyderTimelinePolicy.swift",
                                ROOT / "ci/tests/spyder_timeline_driver.swift", "-o", binary],
                               check=True, timeout=90)
                self.assertIn("PASS conversation anchors", subprocess.check_output([binary], text=True, timeout=20))

    def test_reader_scope_and_interruption(self):
        detail = (CHATS / "ChatDetailView.swift").read_text()
        for operation in ("timelineIndex.landing(", "timelineIndex.unreadBelow(", ".task(id: jump)",
                          "SpyderTimelineReplyGesture(", "visibleIDs(frames: layout.incoming",
                          "guard !Task.isCancelled, readable, jump == request", "jump = nil; highlight = nil"):
            self.assertIn(operation, detail)
        jump = detail.split("private func findReference", 1)[1].split("@ViewBuilder", 1)[0]
        self.assertIn("chat.nativeMoreHistory.contains(contact.id)", jump)
        self.assertIn("$0.verified", jump)
        self.assertNotIn("chat.markRead", jump)
        self.assertNotIn("sendMessage", jump)
