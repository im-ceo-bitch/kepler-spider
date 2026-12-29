import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app_store_distribution as store


class DistributionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.urls = {k: "https://docs.spyder.ac/" + k for k in store.SERVICES}
        self.urls.update(SpyderCaseOrigin="https://support.spyder.ac", SpyderDeletionDays=10)
        self.team = "ABCDEFGHIJ"
        self.prefix = "1234512345"
        self.cert = b"test-distribution-certificate"
        self.fingerprint = hashlib.sha1(self.cert).hexdigest().upper()
        self.ent = {
            "application-identifier": self.prefix + "." + store.BUNDLE,
            "com.apple.developer.team-identifier": self.team,
            "com.apple.security.application-groups": [store.GROUP],
            "aps-environment": "production",
            "get-task-allow": False,
            "keychain-access-groups": [self.prefix + "." + store.BUNDLE,
                                       self.prefix + "." + store.BUNDLE + ".id"]
        }
        self.signer = {"team": self.team, "identity": self.fingerprint, "prefix": self.prefix,
                       "certificate": self.cert, "profile": b"profile",
                       "uuid": "FEDCBA98-0000-1234-ABCD-0123456789AB"}

    def test_distribution_blocked_with_pilot_runtime_and_no_evidence(self):
        result = subprocess.run([sys.executable, str(store.ROOT / "ci/app_store_distribution.py"),
                                 "build", "--output", str(self.root / "out")], capture_output=True)
        self.assertEqual(result.returncode, 2)
        report = json.loads(result.stdout)
        self.assertEqual(report["status"], "BLOCKED")
        self.assertFalse(report["uploaded"])
        self.assertLessEqual({"signing", "evidence", "services", "network"}, report["failed"].keys())
        policy = store.ROOT / "modules/spyder-communication/apple/SpyderMessengerNetworkConfig.swift"
        if 'anchor.chain_id == "spider-names-devnet-1"' in policy.read_text():
            self.assertIn("network_policy", report["failed"])
        policy = store.ROOT / "Console/Features/Onboarding/SpiderGenesisPolicy.swift"
        if 'legalVersion = "pilot-' in policy.read_text():
            self.assertIn("documents", report["failed"])
        self.assertFalse((self.root / "out").exists())

    def test_pilot_configuration_isolated_from_distribution(self):
        import prepare_messenger_pilot as pilot
        base, config, output = (self.root / filename for filename in ("base.json","services.json","pilot.json"))
        source = {"anchor": {"chain_id": "spider-names-devnet-1"}, "push_environment": "production"}
        base.write_text(json.dumps(source))
        config.write_text(json.dumps(self.urls))
        with patch.object(pilot, "run") as run:
            result = pilot.prepare(base, config, output)
            self.assertIn("--network-preflight", run.call_args.args[0])
            self.assertEqual(json.loads(base.read_bytes()), source)
            self.assertEqual(json.loads(output.read_bytes()), {**source, "pilot_services": self.urls})
            self.assertEqual(result, store.digest(output.read_bytes()))
            self.assertEqual(output.stat().st_mode & 0o077, 0)
            with self.assertRaises(FileExistsError):
                pilot.prepare(base, config, output)
            with self.assertRaises(store.Blocked):
                pilot.prepare(output, config, self.root / "new.json")
            config.write_text(json.dumps({**self.urls, "api_key": "forbidden"}))
            with self.assertRaises(store.Blocked):
                pilot.prepare(base, config, self.root / "new.json")
            self.assertFalse((self.root / "new.json").exists())

    def test_canonical_public_settings_only(self):
        self.assertEqual(store.services(json.dumps(self.urls)), self.urls)
        for value in ("https://example.org", "https://127.0.0.1", "https://dev.local",
                      "http://a.bz", "https://a.bz:443", "https://x@y.fm", "https://a.bz/p?q",
                      "https://a.bz/#", "https://a.bz/%2F", "https://a.bz/..hidden",
                      "https://a.bz//file", "https://A.bz", "https://a.bz/../p", "https://a.bz/" + "a"*1024):
            with self.subTest(value), self.assertRaises(store.Blocked):
                store.services(json.dumps({**self.urls, "SpyderTermsURL": value}))
        for change in ({"SpyderCaseOrigin": "https://docs.spyder.ac/"}, {"token": "x"},
                       *({"SpyderDeletionDays": days} for days in (-1, 31, "1", True, 1.0))):
            with self.subTest(change), self.assertRaises(store.Blocked):
                store.services(json.dumps({**self.urls, **change}))
        with self.assertRaises(store.Blocked):
            store.decode('{"field":1,"field":2}')

    def test_test_chain_or_mismatch_never_passes(self):
        for chain in ("spider-names-devnet-1", "pilot", "testnet-2", "main"):
            with self.subTest(chain), self.assertRaises(store.Blocked):
                store.network(json.dumps({"anchor": {"chain_id": chain}, "validators": {
                    "chain_id": chain if chain != "main" else "other"}}).encode())

    def test_public_network_only_and_mandatory_swift_preflight(self):
        config = dict(version=1, anchor=dict(chain_id="main", genesis_hash="a", validator_set_hash="b"),
                      validators=dict(chain_id="main", genesis_hash="a", members=[]),
                      proof_origins=[], directory_origins=[], identity_submit_origin="https://id.spyder.ac",
                      listen_addresses=[], relay_addresses=[], max_age_ms=1, max_future_ms=1, minimum_height=0)
        with patch.object(store, "run", side_effect=store.Blocked("swift refused")) as swift:
            for change in ({"secret": "x"}, {"push_environment": "sandbox"}, {"mailbox_authority": "QQ=="}):
                with self.subTest(change), self.assertRaises(store.Blocked):
                    store.network(json.dumps({**config, **change}).encode())
            swift.assert_not_called()
            with self.assertRaisesRegex(store.Blocked, "swift refused"):
                store.network(json.dumps(config).encode())
            self.assertIn("--network-preflight", swift.call_args.args[0])

    def test_verified_profile_and_keychain_identity(self):
        profile = self.root / "profile.mobileprovision"
        profile.write_bytes(self.signer["profile"])
        metadata = {
            "Entitlements": {**self.ent, "keychain-access-groups": [self.prefix + ".*"]},
            "ApplicationIdentifierPrefix": [self.prefix], "TeamIdentifier": [self.team],
            "DeveloperCertificates": [self.cert], "UUID": self.signer["uuid"],
            "Name": "Distribution", "Platform": ["iOS"],
            "ExpirationDate": datetime.datetime(2099, 1, 1)
        }
        identity = f'1) {self.fingerprint} "Apple Distribution: QA"'.encode()
        with patch.object(store, "run", side_effect=[plistlib.dumps(metadata), identity]):
            self.assertEqual(store.signing(profile, self.team), self.signer)
        for change, keys in (({}, b""), ({"ProvisionedDevices": ["iPhone"]}, identity)):
            with patch.object(store, "run", side_effect=[plistlib.dumps({**metadata, **change}), keys]):
                with self.assertRaises(store.Blocked):
                    store.signing(profile, self.team)

    def test_forbid_unsafe_signed_capabilities(self):
        store.entitlements(self.ent, self.team, self.prefix)
        for key, value in (("get-task-allow", True), ("keychain-access-groups", [self.prefix + ".*"]),
                           ("com.apple.security.application-groups", []), ("aps-environment", "development"),
                           ("com.apple.developer.authentication-services.autofill-credential-provider", True)):
            with self.subTest(key), self.assertRaises(store.Blocked):
                store.entitlements({**self.ent, key: value}, self.team, self.prefix)

    def test_immediate_public_deletion(self):
        immediate = dict(self.urls, SpyderDeletionDays=0)
        self.assertEqual(store.services(json.dumps(immediate)), immediate)
        self.assertEqual(store.services(json.dumps(immediate), public=True), immediate)
        self.assertEqual(store.services(json.dumps(self.urls)), self.urls)
        with self.assertRaises(store.Blocked):
            store.services(json.dumps(self.urls), public=True)

    def test_review_bound_to_build_and_manual_records(self):
        inputs = dict(build_number="31", network_sha256="b" * 64, source_manifest_sha256="a" * 64)
        checks = {}
        for name in store.CHECKS:
            checks[name] = dict(state="passed", exit_code=0, log=name + ".log")
            (self.root / (name + ".log")).write_text("QA run")
        report = dict(schema=2, checks=checks, system="Darwin", source_manifest_unchanged=True,
                      source_manifest_sha256=inputs["source_manifest_sha256"])
        raw = json.dumps(report).encode()
        (self.root / "report.json").write_bytes(raw)
        evidence = {}
        for name in store.REVIEWS:
            path = self.root / (name + ".md")
            path.write_text("QA " + name)
            evidence[name] = store.digest(path.read_bytes())
        review = dict(schema=1, evidence=evidence, reviewer="QA", decision="approved",
                      inputs=dict(inputs, report_sha256=store.digest(raw)))
        (self.root / "review.json").write_text(json.dumps(review))
        store.review(self.root, inputs)
        with self.assertRaises(store.Blocked):
            store.review(self.root, dict(inputs, build_number="32"))
        (self.root / "devices.md").write_text("changed")
        with self.assertRaises(store.Blocked):
            store.review(self.root, inputs)

    def test_staging_isolated_and_local_export_only(self):
        names = ("Config/Console-Info.plist", "project.yml")
        source = {name: store.digest((store.ROOT / name).read_bytes()) for name in names}
        store.stage(self.root, {"sha256": source}, self.urls, self.signer)
        staged = plistlib.loads((self.root / names[0]).read_bytes())
        self.assertEqual({k: staged[k] for k in self.urls}, self.urls)
        self.assertIn("CODE_SIGN_STYLE: Manual", (self.root / "project.yml").read_text())
        for name in names:
            self.assertEqual(source[name], store.digest((store.ROOT / name).read_bytes()))
        options = store.options(self.signer)
        self.assertEqual(options["destination"], "export")
        self.assertEqual(options["method"], "app-store-connect")
        self.assertFalse(options["testFlightInternalTestingOnly"])
        self.assertFalse(options["manageAppVersionAndBuildNumber"])
        self.assertIn("'testFlightInternalTestingOnly': True",
                      (store.ROOT / ".github/workflows/testflight-stable.yml").read_text())

    def test_export_publishes_only_after_two_validations(self):
        source = {name: store.digest((store.ROOT / name).read_bytes())
                  for name in ("Config/Console-Info.plist", "project.yml")}
        args = ({"sha256": source}, self.signer, {"build_number": "31"}, self.urls, b"network")

        def command(cmd, **kwargs):
            self.assertNotIn("--upload-app", cmd)
            if cmd[0] == "xcodebuild" and cmd[-1] == "archive":
                cmd[cmd.index("-archivePath") + 1].mkdir()
            if "-exportArchive" in cmd:
                plist = cmd[cmd.index("-exportOptionsPlist") + 1]
                self.assertEqual(plistlib.loads(plist.read_bytes()), store.options(self.signer))
                export = cmd[cmd.index("-exportPath") + 1]
                export.mkdir()
                (export / "package.ipa").write_bytes(b"ipa")

        with patch.object(store, "run", side_effect=command), patch.object(store, "validate_app") as validate:
            validate.side_effect = [None, store.Blocked("IPA changed"), None, None]
            with self.assertRaises(store.Blocked):
                store.build(self.root / "refused", *args)
            self.assertEqual(list((self.root / "refused").iterdir()), [])
            store.build(self.root / "checked", *args)
            record = json.loads((self.root / "checked/build.json").read_text())
            self.assertEqual(record["ipa_sha256"], store.digest(b"ipa"))
            self.assertFalse(record["uploaded"])
            self.assertEqual(validate.call_count, 4)

    def test_archive_content_must_match_authorized_inputs(self):
        app = self.root / "Console.app"
        app.mkdir()
        (app / store.NETWORK).write_bytes(b"reviewed")
        (app / "embedded.mobileprovision").write_bytes(self.signer["profile"])
        (app / "PrivacyInfo.xcprivacy").write_bytes(
            (store.ROOT / "Console/Resources/PrivacyInfo.xcprivacy").read_bytes())
        info = dict(self.urls, CFBundleIdentifier=store.BUNDLE, CFBundleVersion="2",
                    CFBundleDisplayName="Spider Messenger", CFBundleShortVersionString="1.0")
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        inputs = dict(network_sha256=store.digest(b"reviewed"), build_number="2", version="1.0")

        def codesign(command, cwd=None):
            if "--extract-certificates" in command:
                (Path(cwd) / "codesign0").write_bytes(self.cert)
            if "--entitlements" in command:
                return plistlib.dumps(self.ent)

        with patch.object(store, "run", side_effect=codesign):
            store.validate_app(self.root, self.signer, inputs, self.urls)
            for key, value in (("SpyderDeletionDays", True), ("SpyderCaseOrigin", ""),
                               ("CFBundleVersion", "1")):
                (app / "Info.plist").write_bytes(plistlib.dumps({**info, key: value}))
                with self.subTest(key), self.assertRaises(store.Blocked):
                    store.validate_app(self.root, self.signer, inputs, self.urls)


if __name__ == "__main__":
    unittest.main()
