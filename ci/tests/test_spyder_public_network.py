"""Untrusted inputs and a private, generated network. No requests to DNS or any server."""
import base64
import copy
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import public_network as public
import app_store_distribution as store
try:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
except ModuleNotFoundError as exc:
    if exc.name != 'cryptography':
        raise
    raise unittest.SkipTest("Install cryptography to verify public release controls") from exc


def encoded(obj):
    return json.dumps(obj, separators=(',', ':'), sort_keys=True).encode()


def pub(key):
    return key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw).hex()


def commitment(name, genesis, members):
    def field(value):
        return struct.pack(">I", len(value)) + value.encode()
    data = b'SPIDER/BFT/VALIDATORS/V1\x00' + field(name) + field(genesis) + struct.pack(">Q", len(members))
    return hashlib.sha256(data + b''.join(field(item['public_key']) + struct.pack(">Q", item['power'])
                                          for item in members)).hexdigest()


FILES = [public.CONFIG, public.BUILDER, public.CORE + "UniversalIdentityContract.swift",
         public.CORE + "IdentityNetworkOperation.swift", public.CHAIN + "identity/commitment.rs",
         public.CHAIN + "light_node.rs", "modules/spyder-light-node/ffi/src/lib.rs",
         "modules/spyder-communication/tools/NetworkPreflight.swift",
         "modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift"]


class PublicNetworkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.source = self.root / "source"
        self.key = Ed25519PrivateKey.generate()
        self.chain = "qa-isolated-01"
        self.genesis = public.sha(b"synthetic-public")
        member = dict(public_key=pub(Ed25519PrivateKey.generate()), power=1)
        pin = dict(chain_id=self.chain, genesis_hash=self.genesis,
                   validator_set_hash=commitment(self.chain, self.genesis, [member]))
        self.authority = dict(version=1, **pin, approval_key=pub(self.key),
                              pilot_genesis_hash=public.sha(b"synthetic-pilot"),
                              pilot_validator_keys=[pub(Ed25519PrivateKey.generate())])
        self.network = dict(version=1, anchor=pin,
            push_environment='production', push_origin='https://push.spyder-qa.org',
            mailbox_authority=base64.b64encode(bytes.fromhex(pub(Ed25519PrivateKey.generate()))).decode(),
            validators=dict(chain_id=self.chain, genesis_hash=self.genesis, members=[member]),
            proof_origins=['https://proof-a.spyder-qa.org', 'https://proof-b.spyder-qa.org'],
            directory_origins=['https://dir-a.spyder-qa.org', 'https://dir-b.spyder-qa.org'],
            listen_addresses=['/ip4/0.0.0.0/tcp/0'],
            relay_addresses=['/dns4/relay.spyder-qa.org/tcp/4001/p2p/12D3KooWDpJ7As7BWAwRMfu1VU2WCqNjvq387JEYKDBj4kx6nXTN'],
            identity_submit_origin='https://proof-a.spyder-qa.org',
            max_age_ms=300000, max_future_ms=10000, minimum_height=0)
        for name in FILES:
            path = self.source / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(store.ROOT / name, path)
        self.file = self.source / public.AUTHORITY
        self.file.parent.mkdir(parents=True)
        self.file.write_bytes(encoded(self.authority))
        self.manifest = dict(sha256={k:public.sha((self.source / k).read_bytes()) for k in FILES + [public.AUTHORITY]})
        self.source_hash = public.sha(encoded(self.manifest))
        self.raw = encoded(self.network)
        self.proof = self.sign(self.raw)
        self.approved = self.authorize()

    def sign(self, raw, *, offset=0, key=None):
        issued = int(time.time()) - 30 + offset
        expires = issued + 600
        message = public.message(self.authority, raw, self.source_hash, issued, expires)
        return encoded(dict(issued=issued, expires=expires, signature=(key or self.key).sign(message).hex()))

    def authorize(self, raw=None, proof=None, source_hash=None):
        pin = public.load_authority(self.source, self.manifest)
        return public.authorize(self.manifest, pin, raw or self.raw, proof or self.proof, source_hash or self.source_hash)

    def test_pilot_cannot_select_public_anchor(self):
        original = self.file.read_bytes()
        self.file.unlink()
        with self.assertRaises(public.Refused):
            self.authorize()
        self.file.write_bytes(original + b' ')
        with self.assertRaises(public.Refused):
            self.authorize()
        for fields in (dict(chain_id=public.PILOT), dict(chain_id='qa"code'), dict(pilot_validator_keys=[]),
                       dict(pilot_genesis_hash=self.genesis), dict(approval_key='0'*64),
                       dict(pilot_validator_keys=[self.network['validators']['members'][0]['public_key']])):
            self.file.write_bytes(encoded(dict(self.authority, **fields)))
            self.manifest['sha256'][public.AUTHORITY] = public.sha(self.file.read_bytes())
            with self.subTest(fields=tuple(fields)), self.assertRaises(public.Refused):
                self.authorize()

    def test_authorization_binds_network_and_reviewed_sources(self):
        for invalid in (self.sign(self.raw, offset=-1000), self.sign(self.raw, offset=1000),
                        self.sign(self.raw, key=Ed25519PrivateKey.generate()),
                        self.proof.replace(b'{"expires":', b'{"issued":0,"expires":')):
            with self.assertRaises(public.Refused):
                self.authorize(proof=invalid)
        with self.assertRaises(public.Refused):
            self.authorize(source_hash="d"*64)
        for altered in (self.raw + b' ', self.raw.replace(b"dir-b", b"unreviewed"),
                        self.raw.replace(b"4001", b"6001")):
            with self.assertRaises(public.Refused):
                self.authorize(raw=altered)

    def test_even_approval_alone_does_not_override_the_consensus_pin(self):
        for assignment in (("anchor","chain_id",public.PILOT), ("anchor","genesis_hash","f"*64),
                           ("anchor","validator_set_hash","d"*64), ("validators","members",[]),
                           ("validators","members",[dict(public_key='a'*64, power=999)]),
                           ("validators","members",[dict(public_key='a'*64, power=True)])):
            candidate = copy.deepcopy(self.network)
            candidate[assignment[0]][assignment[1]] = assignment[2]
            raw = encoded(candidate)
            with self.assertRaises(public.Refused):
                self.authorize(raw, self.sign(raw))
        for raw in (self.raw.replace(b"/dns4/relay.spyder-qa.org", b"/ip4/127.0.0.1"),
                    encoded(dict(self.network, pilot_topology="single-vps-v1")),
                    encoded(dict(self.network, pilot_services={}))):
            with self.assertRaises(public.Refused):
                self.authorize(raw, self.sign(raw))

    def test_production_requires_push_mailbox_and_relay(self):
        for field in ("push_environment", "push_origin", "mailbox_authority"):
            config = self.network.copy()
            del config[field]
            with self.subTest(field=field), self.assertRaises(store.Blocked):
                store.validate_settings(encoded(config), public=True)
        raw = encoded(dict(self.network, relay_addresses=[]))
        with self.assertRaises(public.Refused):
            self.authorize(raw, self.sign(raw))

    def test_review_must_match_both_network_builds(self):
        proof = dict(network_sha256=public.sha(self.raw), network_approval_sha256=public.sha(self.proof),
                     network_sources={public.CONFIG: "f"*64})
        expected = dict(proof, source_manifest_sha256=self.source_hash)
        checks = {}
        for name in store.CHECKS:
            log = self.root / (name + ".log")
            log.write_bytes(encoded(proof) + b'\n')
            checks[name] = dict(state="passed", exit_code=0, log=log.name)
        report = encoded(dict(schema=2, system='Darwin', checks=checks, source_manifest_unchanged=True,
                              source_manifest_sha256=self.source_hash))
        (self.root / "report.json").write_bytes(report)
        evidence = {}
        for name in store.REVIEWS:
            (self.root / (name + '.md')).write_bytes(b'QA')
            evidence[name] = public.sha(b'QA')
        (self.root / "review.json").write_bytes(encoded(dict(schema=1, evidence=evidence, reviewer="QA",
            decision="approved", inputs=dict(expected, report_sha256=public.sha(report)))))
        store.review(self.root, expected)
        for name in ("apple_compile_link", "network_preflight"):
            file = self.root / (name + ".log")
            file.write_bytes(encoded(dict(proof, network_sha256="b"*64)))
            with self.assertRaises(store.Blocked):
                store.review(self.root, expected)
            file.write_bytes(encoded(proof))

    def test_generated_tree_rejects_drift_and_never_changes_source(self):
        stage = self.root / "scratch"
        with patch.object(public, "ROOT", self.source):
            with self.assertRaises(public.Refused):
                public.activate(self.source, self.approved, self.raw)
            public.verified_copy(stage, self.manifest)
            generated = public.activate(stage, self.approved, self.raw)
            public.check_staged(stage, generated, self.approved)
            self.assertEqual(len(generated), 6)
            self.assertIn(self.chain, (stage / public.CHAIN / "identity/commitment.rs").read_text())
            self.assertIn(self.genesis, (stage / public.CHAIN / "light_node.rs").read_text())
            with self.assertRaises(public.Refused):
                public.activate(stage, self.approved, self.raw)
            (stage / public.CONFIG).write_bytes(b"")
            with self.assertRaises(public.Refused):
                public.check_staged(stage, generated, self.approved)
        for name in FILES:
            self.assertEqual((self.source/name).read_bytes(), (store.ROOT/name).read_bytes())

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift required')
    def test_approved_profile_runs_real_swift_preflight(self):
        with patch.object(public, 'ROOT', self.source):
            hashes = store.network(self.raw, self.approved)
            stage = self.root / 'staged'
            public.verified_copy(stage, self.manifest)
            self.assertEqual(hashes, public.activate(stage, self.approved, self.raw))
        config = self.root / 'approved.json'
        config.write_bytes(self.raw)
        driver = self.root / 'probe.swift'
        driver.write_text(r"""
import Foundation
@main struct Probe {
    static func main() throws {
        let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let config = try SpyderMessengerNetworkConfig.decode(raw)
        let chain = config.anchor.chain_id, genesis = config.anchor.genesis_hash
        let key = String(repeating: "2", count: 64)
        _ = try UniversalIdentityReference(chainID: chain, genesisHash: genesis, identityID: key)
        let bad = String(repeating: "3", count: 64)
        precondition((try? UniversalIdentityReference(chainID: chain, genesisHash: bad, identityID: key)) == nil)
        func bytes(_ network: String, _ genesis: String) throws -> Data {
            let controller = String(repeating: "4", count: 64)
            let operation = IdentityNetworkOperation(version: 1, chain_id: network, genesis_hash: genesis,
                identity_id: key, sequence: 0, valid_from: 1, valid_until: 33, author_key: key,
                operation: .init(kind: "identity_register", controller_key: controller, device_key: nil, role: nil, name: nil))
            return try operation.signingBytes(expectedGenesis: genesis, expectedIdentity: key,
                expectedDevice: bad, expectedController: controller, expectedName: nil, height: 0)
        }
        let data = try bytes(chain, genesis)
        precondition(!data.isEmpty)
        precondition((try? bytes(chain, bad)) == nil)
        precondition((try? bytes("spider-names-devnet-1", genesis)) == nil)
        #if canImport(CryptoKit)
        precondition((try? SpyderMessengerNetworkConfig.decode(raw + Data([32]))) == nil)
        #endif
        for (name, changed) in [("chain_id", "spider-names-devnet-1"), ("genesis_hash", bad), ("validator_set_hash", bad)] {
            var data = try JSONSerialization.jsonObject(with: raw) as! [String:Any]
            var anchor = data["anchor"] as! [String:Any]
            var validators = data["validators"] as! [String:Any]
            anchor[name] = changed
            if name != "validator_set_hash" { validators[name] = changed }
            data["anchor"] = anchor
            data["validators"] = validators
            let altered = try JSONSerialization.data(withJSONObject: data)
            precondition((try? SpyderMessengerNetworkConfig.decode(altered)) == nil)
        }
    }
}
""")
        exe = self.root / 'probe'
        subprocess.run(['swiftc','-swift-version','6','-j','1','-warnings-as-errors',
                        stage / FILES[-1], stage / public.CONFIG,
                        stage / public.CORE / "UniversalIdentityContract.swift",
                        stage / public.CORE / "IdentityNetworkOperation.swift",driver,'-o',exe],
                       check=True, timeout=60)
        subprocess.run([exe, config], check=True, timeout=10)
