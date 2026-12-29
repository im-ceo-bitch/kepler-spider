"""Exercise the in-memory handoff. Authentication and layout need an Apple device."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BASE = ROOT / "Console/Features/SpyderID"


class PassNativeExperience(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift unavailable")
    def test_session_scoped_handoff(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / "handoff"
            for language in ("5", "6"):
                subprocess.run(["swiftc", "-j", "1", "-warnings-as-errors", "-swift-version", language,
                                BASE / "SpyderPassEntry.swift", ROOT / "ci/tests/spyder_pass_native03_driver.swift",
                                "-o", exe], check=True, timeout=60)
                self.assertIn("PASS one-shot vault", subprocess.check_output([exe], text=True, timeout=15))

    def test_private_editor_and_search(self):
        src = (BASE / "SpyderIDVisualPreview.swift").read_text()
        root = src.split("struct SpyderIDVisualPreview: View", 1)[1].split("private struct SIDVaultCatalog", 1)[0]
        self.assertNotIn("passVerifiedModel", root)
        self.assertNotIn("ChatGPT", root)
        self.assertNotIn("UserDefaults", root)
        self.assertIn("if store.authorizedVault", root)
        self.assertIn("await store.unlock(accounts: ticket.accounts, epoch: ticket.epoch", root)
        self.assertIn("pending.take(session: store.passSession, authorized: store.authorizedVault", root)
        self.assertIn("active: scenePhase == .active, captured: UIScreen.main.isCaptured", root)
        self.assertIn("UIScreen.capturedDidChangeNotification", root)
        self.assertIn("if UIScreen.main.isCaptured { cancelOpeningForCapture() }", root)
        self.assertLess(root.index("guard !Task.isCancelled, !UIScreen.main.isCaptured, store.passSession == session"),
                        root.index("guard wallet.canPublishPass"))
        capture = root.split("private func cancelOpeningForCapture()", 1)[1].split("private func clearRoutes()", 1)[0]
        for command in ("pending.cancel()", "unlockJob?.cancel()", "unlockJob = nil", "if !store.unlocked { store.lock() }"):
            self.assertIn(command, capture)
        for command in ("editor = nil", "reset()", "clearRoutes()"):
            self.assertNotIn(command, capture)
        for kind in ("passwords", "documents", "notes"):
            self.assertIn(f"openVault(.create(.{kind}))", root)
        self.assertIn("editor = SpyderIDRecord(kind: kind)", root)
        self.assertIn("SIDVaultCatalog.match(store.records", root)
        self.assertIn("store.authorizedVault && editorSession == store.passSession", src)
        self.assertIn("try store.save(value, replacingExisting: replacingExisting)", src)
        self.assertIn("editor = smart.newRecord()", src)
        self.assertIn("record.categoryLabel = collection", src)

    def test_identity_sharing_and_release_visibility(self):
        home = (BASE / "SpyderIdentityPlatformHome.swift").read_text()
        self.assertIn("if let certifiedName, let loadedTicket, boundSession,", home)
        self.assertIn("SpyderIdentityInvite(name: certifiedName, identity: loadedTicket.identityID)", home)
        self.assertIn("ShareLink(item: invite.url)", home)
        self.assertLess(home.index("identity.settings"), home.index("SpyderSpacesHome()"))
        settings = (BASE / "SpyderUnifiedIdentityView.swift").read_text()
        self.assertIn("if SpyderUniversalAuthConfiguration.nativeDeviceEnabled, access.identityTicket != nil", settings)
        storage = settings.split("struct SpyderStorageStatusView: View", 1)[1].split("#if DEBUG && SPY_EXPERIMENTAL", 1)
        self.assertEqual(len(storage), 2)
        test_only, release = storage[1].split("#endif", 1)
        self.assertIn("PersonalStorageView(", test_only)
        self.assertNotIn("PersonalStorageView(", storage[0] + release)
        self.assertIn("PassQuickRouter.shared.open(.library)", release)
        data = (BASE / "SpyderPassDataView.swift").read_text()
        self.assertLess(data.index("if PassCloudAvailability.enabled"), data.index("NavigationLink(value: SIDVaultRoute.cloud)"))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift unavailable")
    def test_attachment_boundaries_and_cancellation(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / "reads"
            for language in ("5", "6"):
                subprocess.run(["swiftc", "-j", "1", "-warnings-as-errors", "-swift-version", language,
                                BASE / "SpyderPassAttachmentReader.swift",
                                ROOT / "ci/tests/spyder_pass_native03_attachment_driver.swift",
                                "-o", exe], check=True, timeout=60)
                self.assertIn("PASS bounded attachment", subprocess.check_output([exe], text=True, timeout=15))

    def test_attachment_import_session(self):
        src = (BASE / "SpyderIDVisualPreview.swift").read_text()
        editor = src.split("struct SIDEditView: View", 1)[1].split("struct SIDRecordView:", 1)[0]
        media = (BASE / "SpyderPassCaptureMedia.swift").read_text()
        reader = (BASE / "SpyderPassAttachmentReader.swift").read_text()
        for token in ("FileHandle(", "PDFDocument(", "UIImage(", "UIGraphicsPDFRenderer("):
            self.assertNotIn(token, editor)
        for token in ("PassAttachment.file(", "loadTransferable(type: PassAttachment.self)",
                      "PassAttachment.scanned(", "pass.attachment.progress", "pass.attachment.cancel",
                      "mediaTask?.cancel()", ".onDisappear { ocrTask?.cancel(); cancelImport() }",
                      "if editorSession != session { clearEditor() }"):
            self.assertIn(token, editor)
        publish = editor.split("let attachment = try await load()", 1)[1].split("value.fileData = attachment.data", 1)
        self.assertEqual(len(publish), 2)
        for token in ("!Task.isCancelled", "importID == id", "currentEditor", "store.passSession == session",
                      "phase != .background", "!UIScreen.main.isCaptured"):
            self.assertIn(token, publish[0])
        for token in ("PassAttachmentReader.prepare", "url.startAccessingSecurityScopedResource()",
                      "defer { if scoped { url.stopAccessingSecurityScopedResource() } }",
                      "try PassAttachmentReader.read(url)", "data.count <= PassAttachmentReader.limit",
                      "PDFDocument(data: data) != nil || UIImage(data: data) != nil",
                      "(1...10).contains(scan.pageCount)", "guard rendered == pages.count"):
            self.assertIn(token, media)
        self.assertIn("Task.detached(priority: .userInitiated)", reader)
        self.assertIn("onCancel: { worker.cancel() }", reader)
