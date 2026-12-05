from pathlib import Path
import unittest, subprocess, tempfile, shutil, plistlib
ROOT=Path(__file__).resolve().parents[2]; B=ROOT/'Console/Features/SpyderID'
class Pass02(unittest.TestCase):
    def test_sync_policy(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'sync'
            subprocess.run([swift,str(B/'SpyderPassSyncPolicy.swift'),str(ROOT/'ci/tests/spyder_pass_sync_driver.swift'),'-o',str(exe)],check=True,timeout=40)
            self.assertIn('PASS 10 sync scenarios',subprocess.check_output([str(exe)],text=True))
    def test_private_cloud_and_conflict(self):
        cloud=(B/'SpyderPassCloud.swift').read_text(); store=(B/'SpyderIDStore.swift').read_text()
        self.assertIn('privateCloudDatabase',cloud); self.assertIn('.ifServerRecordUnchanged',cloud)
        self.assertIn('guard decision != .conflict',cloud); self.assertIn('payload.owner == owner',cloud)
        self.assertIn('guard current == expected',store); self.assertIn('passAutoJob?.cancel()',store)
    def test_signed_capabilities_and_types(self):
        ent=plistlib.loads((ROOT/'Config/Console.entitlements').read_bytes()); info=plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        # CloudKit is intentionally disabled for this signing profile. Preserve other capabilities.
        for name in ('Console.entitlements', 'Console-PassExtensions.entitlements'):
            caps=plistlib.loads((ROOT/'Config'/name).read_bytes())
            self.assertNotIn('com.apple.developer.icloud-container-identifiers',caps)
            self.assertNotIn('com.apple.developer.icloud-services',caps)
            self.assertIn('group.com.spyder.wallet.id',caps['com.apple.security.application-groups'])
            self.assertIn('$(AppIdentifierPrefix)com.spyder.wallet.id',caps['keychain-access-groups'])
            self.assertIn('$(AppIdentifierPrefix)com.spyder.wallet',caps['keychain-access-groups'])
            self.assertEqual(caps['aps-environment'],'production')
        self.assertIn('group.com.spyder.wallet.id',ent['com.apple.security.application-groups'])
        self.assertEqual(set(x['UTTypeTagSpecification']['public.filename-extension'][0] for x in info['UTExportedTypeDeclarations'] if x['UTTypeIdentifier'].startswith('com.spyder.wallet.pass.')),{'kvault','krecords','kassets'})
    def test_archive_and_drive_guardrails(self):
        p=(B/'SpyderPassPortable.swift').read_text(); d=(B/'SpyderPassDrive.swift').read_text(); v=(B/'SpyderPassTransferView.swift').read_text()
        self.assertIn('AES.GCM.seal',p); self.assertIn('AES.GCM.open',p); self.assertIn('Set(records.map',p)
        self.assertIn('guard try readManifest(url, key: key) == records',d); self.assertIn('validTag(tag)',d)
        self.assertNotIn('removeItem',d); self.assertIn('try PassPortable.readFile(url) == document.data',v)
        self.assertIn('store.mergePortable(preview)',v)
