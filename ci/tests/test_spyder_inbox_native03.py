from pathlib import Path
import json
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHATS = ROOT / "Console/Features/Chats"


def strings(path):
    result = {}
    for line in path.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith('//'):
            continue
        match = re.fullmatch(r'\s*("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");\s*', line)
        if match is None:
            raise AssertionError((path.name, line[:40]))
        key, value = (json.loads(x) for x in match.groups())
        if key in result:
            raise AssertionError('Duplicate key ' + key)
        result[key] = value
    return result


class InboxNative(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift unavailable')
    def test_inbox_decisions(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'inbox'
            for v in ['5', '6']:
                subprocess.run(['swiftc', '-warnings-as-errors', '-swift-version', v,
                                CHATS/'SpyderInboxPolicy.swift', ROOT/'ci/tests/spyder_inbox_driver.swift',
                                '-o', exe], check=True, timeout=90, cwd=ROOT)
                self.assertIn("PASS inbox filter", subprocess.check_output([exe], text=True, timeout=10))

    def test_search_is_filtered_and_never_marks_read(self):
        service = (ROOT/'Console/ChatLive/SpyderChatService.swift').read_text()
        search = service.split('func searchNativeHistory(', 1)[1].split('func refreshNativeState(', 1)[0]
        for x in ('current()', 'known.contains(id)', 'privacy?.blocked == false', 'publish(batch)', 'verified'):
            self.assertIn(x, search)
        self.assertNotIn('markRead(', search)
        self.assertNotIn('sendMessage(', search)
        root = (CHATS/'SpyderCandidateChatsRoot.swift').read_text()
        for gate in ('scope == searchScope', 'chat.candidateMessageEpoch', 'ownsRoute(contact.id)',
                     'if !value { closeTransientViews() }', 'onInterruptedInvite?()', 'sessionReady'):
            self.assertIn(gate, root)
        history = (CHATS/'SpyderMessengerHistoryView.swift').read_text()
        self.assertIn('epoch == chat.candidateMessageEpoch', history)
        self.assertIn('SpyderMessengerTimeline.isWebLink(url) { openURL(url) }', history)

    def test_permission_strings_follow_the_app_languages(self):
        plist = plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        expected = {k: v for k, v in plist.items() if k.endswith('UsageDescription')}
        self.assertEqual(6, len(expected))
        values = []
        for lang in ('ru', 'en', 'uz'):
            loc = ROOT/'Console/Resources'/(lang+'.lproj')
            messages = strings(loc/'InfoPlist.strings')
            self.assertEqual(messages.keys(), expected.keys())
            self.assertTrue(all(x.strip() for x in messages.values()))
            values.append(messages)
            if lang == 'ru':
                self.assertEqual(messages, expected)
            table = (loc/'Localizable.strings').read_text()
            for key in ('Имя .spyder', 'Проверяем реестр…', 'Устанавливаем защищённую сессию…', 'Сообщение…', 'Отправлено'):
                self.assertIn('"' + key + '" = ', table)
            if lang == 'uz':
                self.assertIn('"Сообщение…" = "Xabar…";', table)
        for key in expected:
            self.assertEqual(len({t[key] for t in values}), 3)
