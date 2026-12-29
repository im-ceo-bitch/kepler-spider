"""Portable structural checks and isolated Swift policy driver. No device claims."""
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHATS = ROOT / "Console/Features/Chats"
QA = ROOT / "qa/NativeExperience"


class NativeExperience(unittest.TestCase):
    def test_ui_route_matches_accessibility_identifiers(self):
        test = (QA / "SpyderEntryUITests.swift").read_text()
        screens = ROOT / "Console/Features/Onboarding"
        source = "\n".join((screens / name).read_text() for name in
                           ("WalletOnboardingView.swift", "SpyderFirstProfileView.swift"))
        identifiers = set(re.findall(r'"(entry\.\w+)"', test))
        self.assertTrue({"entry.create", "entry.existing", "entry.username", "entry.preview", "entry.localCreate",
                         "entry.back", "entry.acceptTerms", "entry.keychain", "entry.recoverWords"} <= identifiers)
        for identifier in identifiers:
            self.assertIn(f'accessibilityIdentifier("{identifier}")', source)
        self.assertNotIn("entry.recovery", test)
        self.assertIn('field.typeText("admin")', test)
        self.assertIn('"adminqa.spyder"', test)
        self.assertIn("assertNoWebSignIn()", test)
        self.assertEqual(set(re.findall(r'tap\("(entry\.[^"]+)"\)', test)),
                         {"entry.create", "entry.existing", "entry.localCreate", "entry.back", "entry.recoverWords"})
        self.assertNotIn('tap("entry.acceptTerms")', test)
        self.assertNotIn('tap("entry.keychain")', test)
        subprocess.run(["bash", "-n", str(QA / "simulator.sh")], check=True)

    def test_localized_receipts_and_controls(self):
        for language in ["en","ru","uz"]:
            source = (ROOT / f"Console/Resources/{language}.lproj/Localizable.strings").read_text()
            keys = re.findall(r'^"((?:\\.|[^"\\])*)"\s*=\s*"(?:\\.|[^"\\])*"\s*;',source,re.M)
            self.assertEqual(len(keys), len(set(keys)))
            for key in ["Ожидает отправки","Отправлено","Доставлено","Прочитано",
                        "Вложения","К последним сообщениям","Отменить ответ","Отправить сообщение"]:
                self.assertIn(key, keys)

    def test_history_and_composer_wiring(self):
        source = (CHATS / "ChatDetailView.swift").read_text()
        self.assertIn(".scrollPosition(id: $topID", source)
        self.assertNotIn("atBottom || sending", source)
        self.assertNotIn("proxy.scrollTo(first,", source)
        self.assertIn("SpyderConversationPolicy.followTail(", source)
        self.assertIn("persistDraft: true", source)
        self.assertIn(".scrollDismissesKeyboard(.interactively)", source)
        self.assertIn(".submitLabel(.return)", source)
        self.assertIn("chat.usesCandidateEvents ? [] : allMessages.filter", source)
        self.assertIn("readable, ids == readCandidates", source)
        self.assertNotIn("Array(messages.enumerated())", source)
        root = (CHATS / "SpyderCandidateChatsRoot.swift").read_text()
        self.assertNotIn("chat.conversations.first", root)
        self.assertIn("readingPositions.reset()", root)
        self.assertIn("if value == .background { suspendRoute()", root)

    def test_release_flags_stay_closed(self):
        for name in ["docs/messenger/block10/release-status.json","docs/universal-identity/RELEASE_GATE_V1.json"]:
            data = json.loads((ROOT/name).read_text())
            self.assertFalse(data.get("production_ready", False))
            self.assertTrue(any(g["state"] == "blocked" for g in data["gates"]))
        for spec in ROOT.glob("project*.yml"):
            for value in re.findall(r"SWIFT_VERSION:\s*(\S+)",spec.read_text()):
                self.assertEqual(value, '"5.0"')

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable")
    def test_policy_with_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp)/"main.swift"
            main.write_text('''import Foundation
let p = SpyderConversationPolicy.self
for mask in 0..<16 {
    precondition(p.followTail(readable: mask & 1 != 0, nearEnd: mask & 2 != 0,
        dragging: mask & 4 != 0, loadingEarlier: mask & 8 != 0) == (mask == 3))
}
let ids: Set = ["a","b"]
precondition(p.anchor(requested:"b",saved:"a",contains:ids.contains) == "b")
precondition(p.anchor(requested:"x",saved:"a",contains:ids.contains) == "a")
precondition(p.canStoreDraft(String(repeating:"x",count:16384)))
precondition(!p.canStoreDraft(String(repeating:"x",count:16385)))
struct Row: Identifiable { let id: Int }
let rows = SpyderIndexedRows((0..<2048).map { Row(id:$0) })
precondition(rows.last?.id == 2047 && rows.first?.index == 0)
''')
            exe = Path(tmp)/"check"
            subprocess.run(["swiftc","-swift-version","5",str(CHATS/"SpyderConversationPolicy.swift"),str(main),"-o",str(exe)],check=True)
            subprocess.run([str(exe)],check=True)
