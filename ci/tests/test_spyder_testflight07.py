"""No credentials, live DNS, Apple build, or upload. Signed-app boundary is doubled."""
import base64
import json
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import prepare_messenger_pilot as pilot
import spyder_testflight07 as check
from app_store_distribution import Blocked, ROOT, BUILDER, NETWORK, digest

# Syntax-only inputs. None of these addresses is ever contacted.
ORIGIN = "https://identity.spyder-qa.org"
ALERTS = "https://alerts.spyder-qa.org"
PEER = "12D3KooWDpJ7As7BWAwRMfu1VU2WCqNjvq387JEYKDBj4kx6nXTN"
RELAY = "/ip4/8.8.8.8/tcp/7830/p2p/" + PEER


def encoded(value):
    return json.dumps(value, separators=(",", ":"), sort_keys=True).encode()


def fixture():
    chain, genesis, key = check.CHAIN, "a"*64, "b"*64
    def text(value):
        return struct.pack(">I", len(value)) + value.encode()
    body = (b"SPIDER/BFT/VALIDATORS/V1\0" + text(chain) + text(genesis)
            + struct.pack(">Q", 1) + text(key) + struct.pack(">Q", 1))
    return dict(version=1, pilot_topology=check.PILOT, proof_origins=[ORIGIN],
                anchor=dict(chain_id=chain, genesis_hash=genesis, validator_set_hash=digest(body)),
                validators=dict(chain_id=chain, genesis_hash=genesis, members=[dict(public_key=key, power=1)]),
                directory_origins=[ORIGIN], identity_submit_origin=ORIGIN,
                listen_addresses=["/ip4/0.0.0.0/tcp/0", "/ip4/0.0.0.0/udp/0/quic-v1"],
                relay_addresses=[RELAY], minimum_height=0, max_age_ms=300000, max_future_ms=30000,
                mailbox_authority=base64.b64encode(bytes([31])*32).decode(),
                push_origin=ALERTS, push_environment="production",
                pilot_services=dict(SpyderSupportURL="https://spyder-qa.org/support",
                                    SpyderPrivacyURL="https://spyder-qa.org/privacy",
                                    SpyderTermsURL="https://spyder-qa.org/terms",
                                    SpyderDeletionDays=0, SpyderCaseOrigin=ALERTS))


class TestFlight07(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.network, self.services, self.output = [root / x for x in ("base.json", "services.json", NETWORK)]
        base = fixture()
        self.services.write_bytes(encoded(base.pop("pilot_services")))
        self.network.write_bytes(encoded(base))

    def test_same_host_for_apns_and_cases_allowed(self):
        check.guard_bundle(encoded(fixture()))
        check.guard_bundle(encoded({"anchor": {"chain_id": "approved-live"}}))
        with self.assertRaises(Blocked):
            check.store.validate_settings(encoded(fixture()), public=True)

    def test_profiles_do_not_bundle_operator_inputs(self):
        for path in ((), ("anchor",), ("validators",), ("validators", "members", 0), ("pilot_services",)):
            value = fixture()
            target = value
            for name in path:
                target = target[name]
            target["private_key"] = "forbidden"
            with self.subTest(path=path), self.assertRaises(Blocked):
                check.guard_bundle(encoded(value))
        with self.assertRaises(Blocked):
            check.guard_bundle(encoded(fixture())[:-1] + b',"pilot_topology":null}')

    def test_partial_or_sandbox_profile_does_not_enter_testflight(self):
        for field in ("push_origin", "push_environment", "mailbox_authority", "pilot_services"):
            value = fixture()
            del value[field]
            with self.subTest(field=field), self.assertRaises(Blocked):
                check.guard_bundle(encoded(value))
        for change in (dict(push_environment="sandbox"), dict(push_origin=ORIGIN),
                       dict(directory_origins=[ALERTS]), dict(minimum_height=False),
                       dict(identity_submit_origin="https://127.0.0.1"),
                       dict(push_origin="https://fake.workers.dev"), dict(pilot_topology=None),
                       dict(pilot_services=dict(fixture()["pilot_services"], SpyderCaseOrigin=ORIGIN)),
                       dict(pilot_services=dict(fixture()["pilot_services"], SpyderTermsURL=ALERTS+"/terms"))):
            with self.subTest(keys=list(change)), self.assertRaises(Blocked):
                check.guard_bundle(encoded(dict(fixture(), **change)))

    def test_no_local_relay_wrong_transport_or_key_reuse(self):
        for bad in (RELAY.replace("8.8.8.8", "127.0.0.1"), RELAY.replace("tcp", "udp"),
                    RELAY.replace("7830", "7831"), RELAY[:-1], RELAY.replace(PEER, "1"*52)):
            with self.assertRaises(Blocked):
                check.guard_bundle(encoded(dict(fixture(), relay_addresses=[bad])))
        for authority in (bytes(32), bytes(31), bytes.fromhex("b"*64), check.relay_pin(RELAY)):
            with self.assertRaises(Blocked):
                check.guard_bundle(encoded(dict(fixture(), mailbox_authority=base64.b64encode(authority).decode())))

    def test_input_pin_drift_stops_before_staging(self):
        for name in ("network_sha256", "services_sha256"):
            with patch.object(pilot, "run") as action, self.assertRaises(Blocked):
                pilot.prepare(self.network, self.services, self.output, **{name: "0"*64})
            action.assert_not_called()
            self.assertFalse(self.output.exists())
        raw = json.loads(self.network.read_bytes())
        raw["push_environment"] = "sandbox"
        self.network.write_bytes(encoded(raw))
        with patch.object(pilot, "run") as action, self.assertRaises(Blocked):
            pilot.prepare(self.network, self.services, self.output)
        action.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_direct_builder_rejects_before_any_platform_step(self):
        self.output.write_bytes(encoded(dict(fixture(), provider_secret="must-never-be-logged")))
        process = subprocess.run([sys.executable, "-B", ROOT / BUILDER, "--network-config", self.output,
                                  "--platform", "device", "--prepare-testflight"],
                                 capture_output=True, timeout=15)
        self.assertNotEqual(process.returncode, 0)
        self.assertIn(b"Expected only public", process.stderr)
        self.assertNotIn(b"must-never-be-logged", process.stderr + process.stdout)
        self.assertNotIn(b"xcodebuild", process.stdout)
        self.assertNotIn(b"swiftc", process.stdout)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift 6 required")
    def test_prepared_network_is_consumed_by_swift_and_immutable(self):
        resource = encoded(fixture())
        actual = pilot.prepare(self.network, self.services, self.output,
                               network_sha256=digest(self.network.read_bytes()),
                               services_sha256=digest(self.services.read_bytes()))
        self.assertEqual(self.output.read_bytes(), resource)
        self.assertEqual(actual, digest(resource))
        self.assertEqual(self.output.stat().st_mode & 0o077, 0)
        result = check.check(self.output, actual)
        self.assertTrue(result["swift_preflight"])
        for key in ("signed_app_verified", "upload_performed", "live_network_checked"):
            self.assertFalse(result[key])
        self.output.write_bytes(resource + b"\n")
        with self.assertRaises(Blocked):
            check.check(self.output, actual)
        with self.assertRaises(Blocked):
            check.check(self.network, digest(self.network.read_bytes()))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift 6 required")
    def test_real_runtime_accepts_the_same_bundled_resource(self):
        # Run the production Swift loaders on a local host executable. No
        # substitutions for the network, mailbox, push or case URL policies.
        root = self.output.parent
        exe = root / "PilotRuntime"
        config = self.output
        if sys.platform == "darwin":
            contents = root / "Fixture.app" / "Contents"
            exe = contents / "MacOS/PilotRuntime"
            config = contents / "Resources" / NETWORK
            exe.parent.mkdir(parents=True)
            config.parent.mkdir()
            (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
                CFBundleExecutable=exe.name, CFBundleIdentifier="org.spyder-qa.PilotProbe",
                CFBundlePackageType="APPL")))
        config.write_bytes(encoded(fixture()))
        program = root / "Probe.swift"
        program.write_text('''import Foundation

@main struct PilotRuntime {
    static func main() throws {
        guard let resource = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json")
        else { throw SpyderMessengerNetworkConfig.Failure.missing }
        let config = try SpyderMessengerNetworkConfig.decode(Data(contentsOf: resource))
        try config.validateFreshEnrollment()
        precondition(config.pilotPublicationOrigin?.absoluteString == "https://identity.spyder-qa.org")
        let push = SpyderPushConfiguration.bundled()
        precondition(push?.push_environment == "production")
        precondition(push?.push_origin == "https://alerts.spyder-qa.org")
        precondition(SpyderMailboxProvisioning.authority() == Data(repeating: 31, count: 32))
        precondition(SpyderOperator.origin == push?.push_origin && SpyderOperator.deadline == 0)
        precondition(SpyderOperator.link("SpyderTermsURL")?.absoluteString == "https://spyder-qa.org/terms")
    }
}
''')
        sources = ["modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift",
                   "modules/spyder-communication/apple/SpyderMessengerNetworkConfig.swift",
                   "Packages/SpyderCore/Sources/SpyderCore/ServiceCase.swift",
                   "Console/ChatLive/SpyderPushSubscription.swift",
                   "Console/ChatLive/SpyderMailboxProvisioning.swift", "Console/Security/SpyderOperator.swift"]
        subprocess.run(["swiftc", "-D", "SPYDER_MESSENGER_V2", "-swift-version", "6", "-j", "1", "-warnings-as-errors",
                        *sources, program, "-o", exe], cwd=ROOT, check=True, timeout=90)
        subprocess.run([exe], cwd=root, check=True, timeout=15)

    def test_archive_gate_reuses_signed_product_verifier(self):
        app = self.network.parent / "Console.app"
        app.mkdir()
        data = encoded(fixture())
        expected = digest(data)
        (app / NETWORK).write_bytes(data)
        (app / "Info.plist").write_bytes(plistlib.dumps({}))
        with patch.object(check.platform, "system", return_value="Darwin"), \
                patch.object(check.store, "signing", return_value={"test": True}), \
                patch.object(check.store, "validate_app") as signed:
            check.validate_host(app, "A123456789", "74", expected)
            signed.assert_called_once()
            self.assertEqual(signed.call_args.args[2]["network_sha256"], expected)
            self.assertEqual(signed.call_args.args[2]["build_number"], "74")
            (app / "Info.plist").write_bytes(plistlib.dumps({"SpyderDeletionDays": 0}))
            with self.assertRaises(Blocked):
                check.validate_host(app, "A123456789", "74", expected)
            (app / "Info.plist").write_bytes(plistlib.dumps({}))
            (app / NETWORK).write_bytes(data + b" ")
            with self.assertRaises(Blocked):
                check.validate_host(app, "A123456789", "74", expected)
            signed.assert_called_once()


if __name__ == "__main__":
    unittest.main()
