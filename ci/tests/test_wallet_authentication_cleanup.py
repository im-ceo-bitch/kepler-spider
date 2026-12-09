"""Onboarding UI source guards; not a device or security audit."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]

class AuthenticationCleanupTests(unittest.TestCase):
    def test_primary_actions_and_demo_separation(self):
        source = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        welcome = source.split('private var welcome: some View',1)[1].split('private var keychainRecovery',1)[0]
        self.assertIn('Button("Создать Spyder ID")', welcome)
        self.assertIn('Button("Создать новый кошелёк")', welcome)
        self.assertIn('Button("Восстановить Spyder ID · 24 слова")', welcome)
        self.assertIn('DisclosureGroup(isExpanded: $showRecoveryOptions)', welcome)
        self.assertNotIn('SpyderReviewDemoView()', source)
        self.assertNotIn('Попробовать демо', source)
        self.assertIn('if identityEligible { connectIdentity() }', source)
        self.assertIn('Предрелизная версия.', welcome)
    def test_sensitive_recovery_gates_preserved(self):
        source = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        qr = (ROOT / 'Console/Features/Onboarding/WalletQRRecoveryViews.swift').read_text()
        self.assertIn('guard testPhraseOnly, let phrase = recovery.completePhrase, isValidImport', source)
        self.assertIn('guard !cloudBusy, testPhraseOnly else', source)
        self.assertIn('guard consent, access.sessionReady, access.unlocked', qr)
        self.assertIn('.disabled(!consent)', qr)
        self.assertNotIn('Только тестовый кошелёк', qr)
        self.assertIn('Не используйте его для кошельков с реальными средствами', qr)
