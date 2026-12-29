"""Block03 source integration checks, plus the portable Swift policy runtime."""
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SID = ROOT / "Console/Features/SpyderID"
ONBOARD = ROOT / "Console/Features/Onboarding"

def read(path):
    return path.read_text()

def strings(path):
    result = {}
    for line in read(path).splitlines():
        match = re.fullmatch(r'\s*("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");\s*', line)
        if match:
            key, value = map(json.loads, match.groups())
            if key in result: raise AssertionError(f"Duplicate localization key: {key}")
            result[key] = value
        elif line.strip() and not line.strip().startswith(("//", "/*", "*")):
            raise AssertionError(f"Unparsed localization: {line}")
    return result

class IdentityExperienceBlock03(unittest.TestCase):
    def test_registered_chats_local_id_and_explicit_routes(self):
        root = read(ONBOARD / "SpyderIdentityOnlyRootView.swift")
        default = root.split("private var initialTab:", 1)[1].split("private var unread:", 1)[0]
        self.assertIn("guard SpyderMessengerCutoverPolicy.nativeLinked, pendingAccount.isEmpty", default)
        self.assertIn("!SpiderGenesisPolicy.registrationPending(), access.identityTicket != nil", default)
        self.assertLess(default.index("else { return .identity }"), default.index("return .chats"))
        self.assertIn("let activeTab = selected ?? initialTab", root)
        self.assertIn("selected = .contacts", root)
        self.assertIn("selected = .vault", root)
        self.assertIn("selected = .chats", root)
        self.assertIn("if value != .vault { passRequest = nil; passStore.lock()", root)
        self.assertEqual(re.findall(r'\.tag\(WalletTab\.(\w+)\)', root), ["chats","contacts","vault","identity"])
        for route in ("openChat()", "openPassShortcut()", "routeExternalInvite()", ".spyderChatOpenRequested", "passStore.lock()"):
            self.assertIn(route, root)
        self.assertIn(".id(access.identitySessionEpoch)", root)

    def test_local_home_and_name_verification(self):
        home = read(SID / "SpyderIdentityPlatformHome.swift")
        for value in ("SpyderNativeWalletBackend", "chat.candidateReady", "chat.activePersonaID", "IdentityNetworkOperation.label(chat.myUsername)", 'chat.myUsername == label + ".spyder"', "access.isCurrentIdentity(loadedTicket", "SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID)"):
            self.assertIn(value, home)
        for bad in ("URLSession", "SpyderAccountNetwork()", "network.submit(", "WalletVault.", "profile.domain"):
            self.assertNotIn(bad, home)
        self.assertIn("if phase != .active", home)

    def test_profile_editor_same_identity_and_atomic_avatar(self):
        view = read(SID / "SpyderUnifiedIdentityView.swift")
        profile = read(SID / "SpyderIdentityProfilePolicy.swift")
        photo = read(SID / "SpyderIdentityAvatarStore.swift")
        for value in ("loadedAccount == access.identityTicket?.rootAccountID", "loadedIdentity == access.identityTicket?.identityID", "loadedEpoch == access.identitySessionEpoch", "generation == token, current, !Task.isCancelled", "expected: storedPhoto", "expected: baseline", "onSaved?()"):
            self.assertIn(value, view)
        self.assertIn("var updated = current", profile)
        self.assertNotIn("updated.domain =", profile)
        for value in ("SpiderGenesis", "validIdentity(identity)", "isSymbolicLinkKey", "isExcludedFromBackup", "kCGImageSourceThumbnailMaxPixelSize: 256", "jpegData(compressionQuality:", "expected else", ".atomic, .completeFileProtection"):
            self.assertIn(value, photo)
        for bad in ("URLSession", "WalletVault.", "SpyderAccountNetwork"):
            self.assertNotIn(bad, photo + profile)

    def test_device_authentication_and_pending_operation(self):
        view = read(SID / "SpyderUnifiedIdentityView.swift")
        normal = view.split("if !repair, let ticket = wallet.identityTicket",1)[1].split("} else {",1)[0]
        self.assertIn("PersonalIdentityStore.unlock", normal)
        self.assertIn("cert.identityID == ticket.identityID", normal)
        self.assertNotIn("WalletVault", normal)
        self.assertNotIn("SpyderPersonalSetup", normal)
        panel = read(SID / "SpyderNetworkIdentityPanel.swift")
        self.assertIn("wallet.isCurrentIdentity(ticket", panel)
        self.assertIn("Pending operation metadata is damaged. Resubmission is blocked.", panel)
        self.assertLess(panel.index("UserDefaults.standard.set(try JSONEncoder().encode("), panel.index("try await network.submit"))

    def test_uzbek_localization_and_fallback(self):
        catalog = ROOT / "Console/Resources"
        en = strings(catalog / "en.lproj/Localizable.strings")
        uz = strings(catalog / "uz.lproj/Localizable.strings")
        self.assertTrue(en.keys() <= uz.keys())
        for key in ("Чаты", "Контакты", "Восстановить по 24 словам", "Создать Spider ID", "Язык приложения", "Внешний вид"):
            self.assertNotEqual(uz[key], en.get(key, key), key)
        self.assertGreaterEqual(sum(en.get(k, k) != uz[k] for k in uz), 380)
        pattern = r'%(?:\d+\$)?(?:ll|l)?[@dfisux]'
        for key in en:
            self.assertEqual(re.findall(pattern, en[key]), re.findall(pattern, uz[key]), key)
        self.assertIn('language = "uz"', read(ONBOARD / "SpiderLegalView.swift"))
        self.assertIn('localizedString(forKey: ru, value: en', read(ROOT / "Shared/SpyderID/SpyderIDModels.swift"))

    def test_portable_policy(self):
        swift = shutil.which("swiftc")
        if not swift: self.skipTest("Swift compiler unavailable")
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "identity"
            subprocess.run([swift, "-swift-version", "5", "-warnings-as-errors",
                str(ONBOARD/"SpiderGenesisPolicy.swift"), str(SID/"SpyderIdentityProfilePolicy.swift"),
                str(ROOT/"ci/tests/identity_experience_block03_driver.swift"), "-o",str(exe)],check=True,timeout=60)
            self.assertIn("PASS: profile migration", subprocess.check_output([str(exe)],text=True,timeout=10))
