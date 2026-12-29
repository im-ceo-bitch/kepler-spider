"""Portable final acceptance checks; not a substitute for iOS or network execution."""
import copy
import importlib.util
import json
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
D = ROOT / 'docs/universal-identity'
spec = importlib.util.spec_from_file_location('contract', ROOT / 'ci/verify_spyder_web_contract.py')
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)


class PlatformReleaseBlock08(unittest.TestCase):
    def setUp(self):
        self.expected, _ = v.load(v.EXPECTED)

    def test_all_cumulative_contract_references(self):
        def walk(doc, obj):
            if isinstance(obj, dict):
                if '$ref' in obj:
                    v.resolve(doc, obj['$ref'])
                for value in obj.values():
                    walk(doc, value)
            elif isinstance(obj, list):
                for value in obj:
                    walk(doc, value)
        for path in D.glob('openapi*.json'):
            doc, _ = v.load(path)
            walk(doc, doc)

    def test_same_document_matches_but_not_production(self):
        r = v.compare(self.expected, self.expected)
        self.assertTrue(r['documentation_matches'])
        self.assertFalse(r['production_ready'])
        self.assertEqual(r['expected_operations'], 35)

    def test_missing_method(self):
        actual = copy.deepcopy(self.expected)
        del actual['paths']['/api/v1/identity/device/challenge']['post']
        self.assertEqual(v.compare(self.expected, actual)['counts']['missing'], 1)

    def test_security_changes(self):
        actual = copy.deepcopy(self.expected)
        p = next(op for item in actual['paths'].values() for op in item.values()
                 if isinstance(op, dict) and op.get('x-required-scope'))
        p['x-required-scope'] = 'unreviewed:scope'
        self.assertGreater(v.compare(self.expected, actual)['counts']['review_required'], 0)

    def test_referenced_schema_and_header(self):
        actual = copy.deepcopy(self.expected)
        actual['components']['schemas']['DeviceLoginRequest']['additionalProperties'] = True
        actual['paths']['/api/v1/identity/device/challenge']['post']['responses']['200']['headers'] = {}
        r = v.compare(self.expected, actual)
        row = next(row for row in r['operations'] if row['path'].endswith('/device/challenge'))
        self.assertEqual(row['state'], 'review_required')
        self.assertIn('referenced_components', row['differences'])
        self.assertIn('responses', row['differences'])

    def test_external_broken_and_duplicate_reference_fail(self):
        actual = copy.deepcopy(self.expected)
        actual['paths']['/api/v1/identity/device/challenge']['post']['requestBody'] = {'$ref': 'https://invalid.test/schema'}
        with self.assertRaises(ValueError):
            v.compare(self.expected, actual)
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)/'invalid.json'
            p.write_text('{"openapi":"3.1.0","paths":{},"paths":{}}')
            result = subprocess.run([sys.executable, str(ROOT/'ci/verify_spyder_web_contract.py'), '--web-openapi', str(p)], capture_output=True)
            self.assertEqual(result.returncode, 3)

    def test_genesis_handoff_and_pending_gates(self):
        def read(p): return (ROOT/p).read_text()
        app = read('Console/ConsoleApp.swift')
        genesis = read('Console/Features/Onboarding/SpiderGenesisView.swift')
        self.assertIn('SpiderGenesisPolicy.destination', app)
        self.assertIn('case .localHome', app)
        self.assertIn('synchronizeCandidateSession(authorizedCandidateTicket)', app)
        self.assertIn('guard let ticket = desiredCandidateTicket else { return }', app)
        self.assertIn('handedOff = true; deferredAccount = ""; pendingAccount = ""', genesis)
        self.assertIn('deferredAccount = ticket.rootAccountID // Keep pendingAccount intact.', genesis)
        self.assertIn('chat.endCandidateSession(ticket: ticket)', genesis)
        self.assertIn('SpyderIdentityProfilePolicy.saveGenesis(account: ticket.rootAccountID, expected: baseline', genesis)
        self.assertNotIn('SpyderIdentityAvatarStore', genesis)
        self.assertNotIn('PhotosPicker', genesis)
        self.assertIn('SpyderIdentityAvatarStore.preparePhoto(', read('Console/Features/SpyderID/SpyderUnifiedIdentityView.swift'))
        local = genesis.split('private func continueLocally()', 1)[1].split('private func handleConflict()', 1)[0]
        self.assertNotIn('pendingAccount = ""', local)
        self.assertLess(local.index('chat.endCandidateSession('), local.index('deferredAccount = ticket.rootAccountID'))
        handoff = genesis.split('private func handOffIfReady()', 1)[1].split('private func load()', 1)[0]
        for gate in ('phase == .active', 'completed == 6', 'access.isCurrentIdentity(ticket',
                     'pendingAccount == ticket.rootAccountID', 'deferredAccount != ticket.rootAccountID',
                     'chat.isCandidateReady(for: ticket)', 'chat.activePersonaID == ticket.identityID',
                     'chat.myUsername == verifiedName'):
            self.assertLess(handoff.index(gate), handoff.index('pendingAccount = ""'))
        self.assertIn('!SpiderGenesisPolicy.registrationPending()', read('Console/Security/SpyderUniversalAuthTransport.swift'))

    def test_privacy_resource_and_release_flags(self):
        manifest = plistlib.loads((ROOT/'Console/Resources/PrivacyInfo.xcprivacy').read_bytes())
        self.assertEqual({d['NSPrivacyAccessedAPIType'] for d in manifest['NSPrivacyAccessedAPITypes']},
                         {'NSPrivacyAccessedAPICategoryUserDefaults', 'NSPrivacyAccessedAPICategoryFileTimestamp', 'NSPrivacyAccessedAPICategorySystemBootTime'})
        project = (ROOT/'project.yml').read_text()
        self.assertIn('path: Console/Resources/PrivacyInfo.xcprivacy', project)
        self.assertIn('buildPhase: resources', project)
        config = plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        self.assertFalse(config['SpyderReviewedBrowserAuthMethods'])
        for key in ('NativeDeviceAuth', 'NativeSpaces', 'NativeCards', 'NativeSignature'):
            self.assertIs(config['SpyderReviewed'+key], False)

    def test_web_report_pinned(self):
        report = json.loads((D/'BLOCK08_WEB_COMPATIBILITY.json').read_text())
        self.assertEqual(report['expected_sha256'], v.load(v.EXPECTED)[1])
        self.assertEqual(sum(report['counts'].values()), report['expected_operations'])
        self.assertFalse(report['production_ready'])
        self.assertFalse(report['documentation_matches'])

    def test_runtime_and_profile_policies(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            for version in ('5', '6'):
                exe = Path(tmp)/'genesis'
                files = ['Console/Features/Onboarding/SpiderGenesisPolicy.swift',
                         'Console/Features/SpyderID/SpyderIdentityProfilePolicy.swift',
                         'Console/Security/WalletSessionPolicy.swift',
                         'Console/ChatLive/SpyderMessengerSessionPolicy.swift',
                         'ci/tests/spyder_platform_block08_driver.swift']
                subprocess.run([swift, '-swift-version', version, '-warnings-as-errors', *files, '-o', str(exe)], cwd=ROOT, check=True, timeout=90)
                self.assertIn('PASS Genesis routing', subprocess.check_output([str(exe)], text=True, timeout=15))
