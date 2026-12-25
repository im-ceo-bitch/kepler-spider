import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / 'docs/universal-identity'
VECTOR = DOC / 'test-vector-v1.json'
CORE = ROOT / 'Packages/SpyderCore/Sources/SpyderCore'
CONSOLE = ROOT / 'Console'

class UniversalIdentityTests(unittest.TestCase):
    def setUp(self):
        self.v = json.loads(VECTOR.read_text())

    def test_independent_canonical_bytes(self):
        c = self.v['challenge']
        a = c['account']
        expected = b'SPYDER/UNIVERSAL/DEVICE-SIGNIN/V1\0' + bytes([c['version']])
        for field in [c['audience'], c['purpose'], a['chain_id'], a['genesis_hash'], a['identity_id'],
                      c['device_key'], c['client_nonce'], c['challenge_id'], c['nonce']]:
            raw = field.encode('utf-8')
            expected += struct.pack('>H', len(raw)) + raw
        expected += struct.pack('>QQ', c['issued_ms'], c['expires_ms'])
        self.assertEqual(expected.hex(), self.v['canonical_hex'])
        self.assertEqual(self.v['proof']['challenge'], c)
        for field in self.v['request']:
            self.assertEqual(self.v['request'][field], c[field])
        self.assertEqual(self.v['session']['account'], a)
        self.assertEqual(self.v['session']['challenge_id'], c['challenge_id'])

    def test_vector_ed25519_with_node(self):
        node = shutil.which('node')
        if not node:
            self.skipTest('Node unavailable')
        # Built-in Node crypto verifies a public test key; no dependencies.
        js = """
const fs = require('fs'), crypto = require('crypto'), assert = require('assert');
const f = JSON.parse(fs.readFileSync(process.argv[1]));
const pub = crypto.createPublicKey({key:Buffer.from('302a300506032b6570032100'+f.challenge.device_key,'hex'),format:'der',type:'spki'});
const msg=Buffer.from(f.canonical_hex,'hex'), sig=Buffer.from(f.proof.signature,'hex');
assert(crypto.verify(null,msg,pub,sig));
for (const i of [0,35,msg.length-1]) { const bad=Buffer.from(msg); bad[i]^=1; assert(!crypto.verify(null,bad,pub,sig)); }
const other=crypto.createPublicKey({key:Buffer.from('302a300506032b6570032100'+f.challenge.account.identity_id,'hex'),format:'der',type:'spki'});
assert(!crypto.verify(null,msg,other,sig));
"""
        subprocess.run([node,'-e',js,str(VECTOR)],check=True,timeout=20)

    def test_contract_scope_and_examples(self):
        spec = json.loads((DOC/'openapi.json').read_text())
        schemas = spec['components']['schemas']
        self.assertEqual(spec['servers'], [{'url':'https://id.spyder.ac'}])
        self.assertEqual(set(spec['paths']), {'/api/v1/identity/device/challenge','/api/v1/identity/device/exchange','/api/v1/identity/session/logout'})
        for schema, fixture in [('AccountReference',self.v['request']['account']),('DeviceLoginRequest',self.v['request']),
                                ('DeviceLoginChallenge',self.v['challenge']),('DeviceLoginProof',self.v['proof']),
                                ('SessionDescriptor',self.v['session'])]:
            self.assertEqual(set(schemas[schema]['required']),set(fixture))
            self.assertFalse(schemas[schema]['additionalProperties'])
        scopes=schemas['SessionDescriptor']['properties']['scopes']['items']['enum']
        self.assertEqual(set(scopes),{'profile.read','profile.write','spaces.read','spaces.write'})
        self.assertEqual(self.v['challenge']['expires_ms']-self.v['challenge']['issued_ms'],120000)

    def test_runtime_boundary_wiring(self):
        wallet=(CONSOLE/'Security/WalletVault.swift').read_text()
        local=(CONSOLE/'Security/SpyderUniversalLocalAccount.swift').read_text()
        coord=(CONSOLE/'Security/SpyderUniversalIdentityCoordinator.swift').read_text()
        network=(ROOT/'modules/spyder-communication/apple/SpyderAccountNetwork.swift').read_text()
        signer=(CORE/'LocalIdentityStore.swift').read_text().split('public static func signUniversalDeviceLogin',1)[1]
        self.assertIn('SpyderUniversalLocalAccount.resolve',wallet)
        self.assertIn('binding == persisted',local)
        self.assertIn('authorizedIDs.contains(binding.accountID)',local)
        self.assertIn('SecRandomCopyBytes',coord)
        self.assertLess(coord.index('pending = nil',coord.index('func approve')),coord.index('await network.universalRegistryAccess'))
        self.assertIn('wallet.isCurrentIdentity',coord)
        self.assertIn('awaitingExchange = signed',coord)
        self.assertLess(coord.index('awaitingExchange = nil',coord.index('func acceptSession')),coord.index('lease = try SpyderUniversalSessionLease'))
        self.assertIn('currentTicket == signedAttempt.ticket',local)
        self.assertIn('state.stage == "device_active"',network)
        self.assertIn('$0.revoked_at == nil',network)
        self.assertIn('request.account.genesis_hash == genesis',network)
        self.assertIn('context.evaluatePolicy(.deviceOwnerAuthentication',signer)
        self.assertIn('query(.wallet)',signer)
        self.assertIn('credential.devicePrivateKey',signer)
        self.assertNotIn('WalletVault',signer)
        self.assertNotIn('URLSession',coord)
        self.assertNotIn('UserDefaults',coord)
        self.assertNotIn('SpyderUniversalIdentityCoordinator', (CONSOLE/'ConsoleApp.swift').read_text())

    def test_swift_contract_and_local_session(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable')
        # Build a tiny independent SpyderCore module with no Apple SDK or third-party dependency.
        with tempfile.TemporaryDirectory() as td:
            temp=Path(td)
            ext='dylib' if os.uname().sysname=='Darwin' else 'so'
            lib=temp/('libSpyderCore.'+ext)
            subprocess.run([swift,'-warnings-as-errors','-swift-version','6','-emit-module','-emit-library',
                            '-module-name','SpyderCore',str(CORE/'IdentityNetworkOperation.swift'),
                            str(CORE/'UniversalIdentityContract.swift'),'-emit-module-path',str(temp/'SpyderCore.swiftmodule'),
                            '-o',str(lib)],check=True,timeout=60)
            driver=ROOT/'ci/tests/universal_identity_block01_driver.swift'
            binary=temp/'driver'
            subprocess.run([swift,'-warnings-as-errors','-swift-version','6','-I',td,'-L',td,'-lSpyderCore',
                            '-Xlinker','-rpath','-Xlinker',td,
                            str(CONSOLE/'Security/WalletSessionPolicy.swift'),
                            str(CONSOLE/'Features/SpyderID/SpyderPersonalBinding.swift'),
                            str(CONSOLE/'Security/SpyderUniversalLocalAccount.swift'),str(driver),'-o',str(binary)],
                           check=True,timeout=60)
            subprocess.run([str(binary),str(VECTOR)],check=True,timeout=20)

if __name__=='__main__': unittest.main()
