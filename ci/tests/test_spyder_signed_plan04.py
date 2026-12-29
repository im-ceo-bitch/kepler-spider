"""Exercise private operator provisioning and the exact Swift envelope format."""
import base64
import copy
import importlib.util
import json
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
SIGNER = ROOT / 'deploy/messenger/sign_plan.py'
SPEC = importlib.util.spec_from_file_location(
    'spyder_plan_tools', ROOT / 'modules/spyder-communication/tools/mailbox_plan.py')
PLANS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PLANS)


def openssl(*args, data=b''):
    return subprocess.check_output(['openssl', *args], input=data, stderr=subprocess.DEVNULL)


def pin():
    # Encode a fresh public Ed25519 key in libp2p peer ID form.
    key = openssl('genpkey', '-algorithm', 'ED25519')
    public = openssl('pkey', '-pubout', '-outform', 'DER', data=key)[-32:]
    n = int.from_bytes(bytes.fromhex('2408011220') + public, 'big')
    result = ''
    while n:
        n, digit = divmod(n, 58)
        result = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz'[digit] + result
    return '1' + result


def write(path, value):
    path.write_bytes(value if isinstance(value, bytes) else json.dumps(value).encode())
    path.chmod(0o600)


# Decode the operator file with the actual app parser. Apple runners verify
# with CryptoKit. Other hosts verify the same bytes with OpenSSL.
SWIFT_IMPORT = r"""
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

@main struct Import {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        let data = try Data(contentsOf: file("import.json"))
        let owner = String(repeating: "a7", count: 32), peer = String(repeating: "c1", count: 32)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let item = try SpyderMailboxProvisioning.parse(data, owner: owner, at: now) { signature, message in
            #if canImport(CryptoKit)
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(contentsOf: file("raw")))
            return key.isValidSignature(signature, for: message)
            #else
            try signature.write(to: file("sig"))
            try message.write(to: file("message"))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
            process.arguments = ["pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", file("public").path,
                                 "-sigfile", file("sig").path, "-in", file("message").path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
            #endif
        }
        let expected = try Data(contentsOf: file("plan.json"))
        precondition(item.payload.plan == expected && item.payload.peer == peer)
        precondition(!item.valid(owner: peer, now: now))
        precondition(!item.valid(owner: owner, now: item.payload.expires_ms))
    }
}
"""


@unittest.skipUnless(shutil.which('openssl') and openssl('version').startswith(b'OpenSSL 3.'),
                     'OpenSSL 3 required for Ed25519 operator tool')
class SignedMailboxPlan(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        owner, peer = pin(), pin()
        nodes = []
        for i in range(3):
            relay = pin()
            nodes.append({'relay': relay, 'failure_domain': str(i),
                          'address': f'/ip4/127.0.0.1/udp/{4000+i}/quic-v1/p2p/{relay}'})
        inbound, _, _ = PLANS.create(nodes, owner, peer)
        _, offer, _ = PLANS.create(nodes, peer, owner)
        cls.combined = PLANS.combine(inbound, offer)
        cls.ids = {'owner': 'a7'*32, 'peer': 'c1'*32}

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name).resolve()
        self.key, self.plan, self.scope, self.output = [
            self.folder / name for name in ('authority.pem', 'plan.json', 'ids.json', 'import.json')]
        write(self.key, openssl('genpkey', '-algorithm', 'ED25519'))
        write(self.plan, self.combined)
        write(self.scope, self.ids)

    def run_cli(self, *args, ok=True):
        proc = subprocess.run([sys.executable, SIGNER, *args], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=20)
        self.assertEqual(proc.returncode == 0, ok)
        if args[0] != 'public-key' or not ok:
            self.assertFalse(proc.stdout)
        if ok:
            self.assertFalse(proc.stderr)
        else:
            self.assertTrue(proc.stderr.startswith(b'Mailbox plan signing failed.'))
            self.assertLess(len(proc.stderr), 120)
        return proc.stdout

    def sign(self, ok=True):
        self.run_cli('sign', self.key, self.plan, self.scope, self.output, ok=ok)

    def test_combined_plan_interoperability_and_signature_scope(self):
        pub = base64.b64decode(self.run_cli('public-key', self.key).strip(), validate=True)
        self.assertEqual(len(pub), 32)
        self.assertEqual(openssl('pkey','-pubout','-outform','DER',data=self.key.read_bytes()),
                         bytes.fromhex('302a300506032b6570032100') + pub)
        start = time.time_ns()//1_000_000
        self.sign()
        self.assertEqual(stat.S_IMODE(self.output.stat().st_mode), 0o600)
        env = json.loads(self.output.read_bytes())
        self.assertEqual(set(env), {'payload', 'signature'})
        data = base64.b64decode(env['payload'], validate=True)
        payload = json.loads(data)
        self.assertEqual(set(payload), {'version','owner','peer','issued_ms','expires_ms','plan'})
        self.assertEqual(payload['version'], 1)
        self.assertTrue(start <= payload['issued_ms'] <= time.time_ns()//1_000_000)
        self.assertEqual(payload['expires_ms'] - payload['issued_ms'], 1_800_000)
        self.assertEqual(payload['owner'], self.ids['owner'])
        self.assertEqual(payload['peer'], self.ids['peer'])
        self.assertTrue(base64.b64decode(payload['plan'], validate=True) == self.plan.read_bytes())
        signature = base64.b64decode(env['signature'], validate=True)
        self.assertEqual(len(signature), 64)
        public, sig, message = [self.folder / name for name in ('public', 'sig', 'message')]
        write(public, openssl('pkey', '-pubout', data=self.key.read_bytes()))
        write(sig, signature)
        verify = ['openssl', 'pkeyutl', '-verify', '-rawin', '-pubin',
                  '-inkey', public, '-sigfile', sig, '-in', message]
        for valid, body in [(True, b'SPYDER-MAILBOX-IMPORT-V1\n' + data),
                            (False, b'SPYDER-MAILBOX-IMPORT-V1\n\n' + data),
                            (False, b'SPYDER-MAILBOX-IMPORT-V1\n' + data + b' ')]:
            write(message, body)
            proc = subprocess.run(verify, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.assertEqual(proc.returncode == 0, valid)
        if shutil.which('swiftc'):
            write(self.folder / 'raw', pub)
            source = self.folder / 'Import.swift'
            program = self.folder / 'import'
            source.write_text(SWIFT_IMPORT)
            files = ROOT / 'Console/ChatLive'
            subprocess.run(['swiftc', '-j', '1', '-swift-version', '6', '-warnings-as-errors',
                            files/'SpyderPushSubscription.swift', files/'SpyderMailboxProvisioning.swift',
                            source, '-o', program], check=True, timeout=90)
            subprocess.run([program, self.folder, shutil.which('openssl')], check=True,
                           stdout=subprocess.DEVNULL, timeout=15)
        previous = self.output.read_bytes()
        self.sign(ok=False)
        self.assertTrue(self.output.read_bytes() == previous)

    def test_bad_routes_are_never_signed(self):
        for mutation in [
            lambda p: p.update(peer=p['owner']),
            lambda p: p.update(owner='A'*44),
            lambda p: p.update(write=[]),
            lambda p: p['read'].append(p['read'][0]),
            lambda p: p['write'][0].update(relay=p['owner']),
            lambda p: p['write'][0].update(relay=p['write'][1]['relay']),
            lambda p: p['read'][0].update(read='0'*64),
            lambda p: p['read'][0].update(secret='extra'),
            lambda p: p['addresses'][0].update(address=p['addresses'][1]['address']),
            lambda p: p['addresses'][0].update(address='/dns4/a.workers.dev/tcp/1234/p2p/' + p['addresses'][0]['relay']),
            lambda p: p['addresses'].pop(),
        ]:
            plan = copy.deepcopy(self.combined)
            mutation(plan)
            write(self.plan, plan)
            self.sign(ok=False)
            self.assertFalse(self.output.exists())

    def test_private_permissions_regular_files_and_key_type(self):
        for path in [self.plan, self.scope, self.key]:
            path.chmod(0o640)
            self.sign(ok=False)
            path.chmod(0o600)
        self.folder.chmod(0o755)
        self.sign(ok=False)
        self.folder.chmod(0o700)
        original = self.key.rename(self.folder / 'original')
        self.key.symlink_to(original)
        self.sign(ok=False)
        self.key.unlink()
        write(self.key, openssl('genpkey','-algorithm','X25519'))
        self.sign(ok=False)
        self.assertFalse(self.output.exists())

    def test_invalid_owner_and_ambiguous_json(self):
        for value in [dict(self.ids, owner=self.ids['peer']), dict(self.ids, peer='0'*64),
                      dict(self.ids, owner='A'*64), dict(self.ids, expires_ms=1),
                      b'{"owner":"' + b'1'*64 + b'",' + json.dumps(self.ids).encode()[1:]]:
            write(self.scope, value)
            self.sign(ok=False)
        write(self.scope, self.ids)
        write(self.plan, b' ' * 32769)
        self.sign(ok=False)
        self.assertFalse(self.output.exists())
