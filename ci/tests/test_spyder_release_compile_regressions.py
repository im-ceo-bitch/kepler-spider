"""Guard known Xcode failures. These tests are NOT an Apple SDK compile."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]

class ReleaseCompileRegressions(unittest.TestCase):
    def test_speech_error_assignment_uses_property(self):
        speech = (ROOT/'Console/Features/SpyderID/SpyderPassSpeech.swift').read_text()
        self.assertIn('catch { cancel(); self.error = sidText(', speech)
        self.assertNotIn('catch { cancel(); error =', speech)
        self.assertIn('req.requiresOnDeviceRecognition = true', speech)

    def test_wallet_root_has_opaque_compiler_boundaries(self):
        root = (ROOT/'Console/WalletRootView.swift').read_text()
        stages = ['overlayRoot', 'modalRoot', 'shortcutRoot', 'notificationRoot', 'platformRoot', 'body']
        for previous, current in zip(stages, stages[1:]):
            self.assertIn(f'var {current}: some View {{\n        {previous}', root)
        self.assertIn('private var modalBinding: Binding<WalletModal?>', root)
        self.assertIn('private var touchBinding: Binding<Bool>', root)
        self.assertIn('.sheet(item: modalBinding)', root)
        self.assertIn('.fullScreenCover(isPresented: touchBinding', root)
        body = root.split('    var body: some View {', 1)[1].split('    private func openPassShortcut()', 1)[0]
        self.assertLessEqual(body.count('.onChange('), 4)
        self.assertNotIn('AnyView(', root.split('    private var overlayRoot:', 1)[1].split('    private func openPassShortcut()', 1)[0])

    def test_detached_identity_auth_captures_value_before_task(self):
        view = (ROOT/'Packages/SpyderCore/Sources/SpyderCore/PersonalStorageView.swift').read_text()
        self.assertIn('let identityRole = role', view)
        self.assertIn('Task.detached { try PersonalIdentityStore.unlock(role: identityRole) }', view)

if __name__ == '__main__':
    unittest.main()
