#!/usr/bin/env python3
"""Preflight and local App Store export. No uploads, portal changes or pilot overrides."""
import argparse
import base64
from fnmatch import fnmatchcase
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from xml.parsers.expat import ExpatError

import license_audit
import release_artwork
import public_network
import spyder_device_quality
from signing import verify_profile
from verify_production_snapshot import MANIFEST, ROOT, verify

BUNDLE = "com.spyder.wallet"
GROUP = "group.com.spyder.wallet.id"
BUILDER = "modules/spyder-communication/tools/build_apple_candidate.py"
NETWORK = "SpyderMessengerNetwork.json"
SERVICES = {"SpyderSupportURL", "SpyderPrivacyURL", "SpyderTermsURL", "SpyderCaseOrigin"}
CHECKS = ("source_integrity source_integrity_after repo_static platform_python messagechain "
          "mailbox_plan mailbox_sql inventory provision push_sql production_security media_vector "
          "local_candidate network_preflight rust_feature_matrix apple_compile_link web_contract").split()
REVIEWS = ("devices", "network", "moderation-deletion", "privacy-licenses", "review-access")
TOOLS = "xcodebuild xcodegen xcrun security codesign ditto ruby cargo rustup rustc cmake ninja protoc swiftc"


class Blocked(Exception):
    pass


def require(ok, message):
    if not ok:
        raise Blocked(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path, limit=1024 * 1024):
    require(path and not path.is_symlink() and path.is_file()
            and 0 < path.stat().st_size <= limit, "Missing, symlinked or oversized input")
    data = path.read_bytes()
    require(0 < len(data) <= limit, "Invalid input size")
    return data


def decode(raw):
    def unique(pairs):
        result = dict(pairs)
        require(len(pairs) == len(result), "Duplicate JSON key")
        return result
    result = json.loads(raw, object_pairs_hook=unique)
    require(isinstance(result, dict), "Expected JSON object")
    return result


def public_url(value, *, origin=False):
    # Deliberately conservative subset of the app's accepted URLs.
    require(isinstance(value, str) and len(value) <= 1024, "Invalid service URL")
    m = re.fullmatch(r"https://([a-z0-9.-]{3,253})((?:/[A-Za-z0-9_~-][A-Za-z0-9_.~-]*)*/?)", value)
    require(m and not (origin and m[2]), "Expected canonical HTTPS URL")
    host = m[1]
    reserved = ("example.com", "example.org", "example.net", "example", "invalid", "test",
                "local", "internal", "localhost", "onion", "workers.dev")
    require(re.search(r"\.[a-z]{2,63}$", host)
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                    for part in host.split("."))
            and not any(host == h or host.endswith("." + h) for h in reserved),
            "Invalid or reserved host")


def services(raw, *, public=False):
    settings = decode(raw)
    require(settings.keys() == SERVICES | {"SpyderDeletionDays"}, "Supply the four service URLs and deletion term")
    days = settings["SpyderDeletionDays"]
    require(type(days) is int and 0 <= days <= 30, "Deletion term must be an integer from 0 to 30 days")
    require(not public or days == 0, "Public release requires immediate erasure")
    for name in SERVICES:
        public_url(settings[name], origin=name == "SpyderCaseOrigin")
    return settings


def validate_settings(raw, *, public):
    settings = decode(raw)
    chain = settings["anchor"]["chain_id"]
    require(isinstance(chain, str) and chain == settings["validators"]["chain_id"]
            and not re.search("devnet|testnet|sandbox|local|staging|demo|pilot", chain, re.I),
            "Test or mismatched network")
    # Never ship stray operator-only fields or a push sandbox in the signed bundle.
    required = {"version", "anchor", "validators", "proof_origins", "directory_origins",
                "identity_submit_origin", "listen_addresses", "relay_addresses", "max_age_ms",
                "max_future_ms", "minimum_height"}
    optional = {"push_environment", "push_origin", "mailbox_authority"}
    require(required <= settings.keys() <= required | optional
            and settings["anchor"].keys() == {"chain_id", "genesis_hash", "validator_set_hash"}
            and settings["validators"].keys() == {"chain_id", "genesis_hash", "members"}
            and all(v.keys() == {"public_key", "power"} for v in settings["validators"]["members"]),
            "Unexpected fields in bundled network configuration")
    if "push_environment" in settings or "push_origin" in settings:
        require(settings.get("push_environment") == "production", "APNs must use production")
        public_url(settings.get("push_origin"), origin=True)
    if "mailbox_authority" in settings:
        key = base64.b64decode(settings["mailbox_authority"], validate=True)
        require(len(key) == 32 and any(key), "Invalid mailbox authority")
    for value in [*settings["proof_origins"], *settings["directory_origins"], settings["identity_submit_origin"]]:
        public_url(value.removesuffix("/"), origin=True)
    if public:
        require(optional <= settings.keys(), "This release requires APNs and a mailbox authority")


def network(raw, approved=None, *, apple=False):
    validate_settings(raw, public=approved is not None)
    with tempfile.TemporaryDirectory() as d:
        config = Path(d) / NETWORK
        config.write_bytes(raw)
        # Executes the Swift policy used by the app, including enrollment and relay checks.
        if approved is None:
            # Default builder is pilot-only and cannot approve a public network.
            run([sys.executable, BUILDER, "--network-preflight", "--network-config", config])
            raise Blocked("An independent public network approval is required")
        source = Path(d) / "src"
        public_network.verified_copy(source, approved.manifest)
        changed = public_network.activate(source, approved, raw)
        run([sys.executable, BUILDER, "--network-preflight", "--network-config", config], cwd=source)
        if apple:
            run([sys.executable, BUILDER, "--platform", "device", "--network-config", config],
                cwd=source, quiet=False)
        public_network.check_staged(source, changed, approved)
        return changed


def device_quality(directory, inputs):
    require(directory and directory.is_dir() and not directory.is_symlink(), "Missing device measurements")
    raw = read(directory / "devices.json", spyder_device_quality.LIMIT)
    try:
        result = spyder_device_quality.evaluate(raw, inputs)
    except spyder_device_quality.Invalid as exc:
        raise Blocked(str(exc)) from exc
    require(result["measurement_thresholds_met"], "Device thresholds failed. Inspect spyder_device_quality.py --check")
    # The operator's existing review binds the exact measured bytes as well
    # as the separate human review, build number, version, source and network.
    inputs["device_quality_sha256"] = result["device_quality_sha256"]


def review(directory, expected):
    require(directory and directory.is_dir() and not directory.is_symlink(), "Missing evidence directory")
    report_raw = read(directory / "report.json")
    report = decode(report_raw)
    require(report["schema"] == 2 and report["system"] == "Darwin"
            and report["source_manifest_sha256"] == expected["source_manifest_sha256"]
            and report["source_manifest_unchanged"] is True, "Stale or wrong acceptance report")
    for name in CHECKS:
        result = report["checks"][name]
        log = directory / (name + ".log")
        require(result["state"] == "passed" and result["exit_code"] == 0
                and result["log"] == log.name and not log.is_symlink() and log.is_file(),
                f"Acceptance check absent or incomplete: {name}")
        if name in ("network_preflight", "apple_compile_link") and "network_approval_sha256" in expected:
            # Both logs must terminate with the exact approved network, not an
            # earlier pilot build which also happened to pass preflight.
            with log.open("rb") as stream:
                stream.seek(max(0, log.stat().st_size - 65536))
                lines = stream.read().splitlines()
            require(lines and decode(lines[-1]) == {
                k: expected[k] for k in ("network_sha256", "network_approval_sha256", "network_sources")
            }, "Acceptance is for a different network or generated policy")
    approval = decode(read(directory / "review.json"))
    require(approval["schema"] == 1 and approval["inputs"] == dict(expected, report_sha256=digest(report_raw))
            and approval["decision"] == "approved" and isinstance(approval["reviewer"], str)
            and approval["reviewer"].strip(), "Review missing or for a different build")
    for name in REVIEWS:
        require(approval["evidence"][name] == digest(read(directory / (name + ".md"))),
                f"Review evidence changed: {name}")


def run(command, cwd=ROOT, *, quiet=True):
    result = subprocess.run(command, cwd=cwd, capture_output=quiet)
    require(result.returncode == 0, f"{Path(command[0]).name} exited {result.returncode}")
    return result.stdout


def entitlements(ent, team, prefix, *, profile=False):
    require(ent.get("get-task-allow", False) is False and ent.get("aps-environment") == "production"
            and ent["application-identifier"] == prefix + "." + BUNDLE
            and ent["com.apple.developer.team-identifier"] == team
            and GROUP in ent["com.apple.security.application-groups"]
            and "com.apple.developer.authentication-services.autofill-credential-provider" not in ent,
            "Wrong team, bundle, App Group, capability or APNs environment")
    groups = ent["keychain-access-groups"]
    expected = {prefix + "." + BUNDLE, prefix + "." + BUNDLE + ".id"}
    if profile:
        require(all(any(fnmatchcase(key, p) for p in groups) for key in expected),
                "Profile lacks Keychain access")
    else:
        require(set(groups) == expected and set(ent["com.apple.security.application-groups"]) == {GROUP},
                "Unexpected signed access groups")


def signing(profile, team):
    require(re.fullmatch("[A-Z0-9]{10}", team), "Missing or invalid team ID")
    raw = read(profile, 4 * 1024 * 1024)
    p = plistlib.loads(run(["security", "cms", "-D", "-i", profile]))
    identities = run(["security", "find-identity", "-v", "-p", "codesigning"]).decode()
    installed = set(re.findall(r'([A-F0-9]{40})\s+"Apple Distribution:', identities))
    # Xcode identifies signing certificates by their SHA-1 fingerprint.
    matches = {hashlib.sha1(cert).hexdigest().upper(): cert for cert in p["DeveloperCertificates"]}
    choices = installed.intersection(matches)
    require(len(choices) == 1, "Expected one matching Apple Distribution identity with private key")
    fingerprint = choices.pop()
    try:
        uuid = verify_profile(p, team, BUNDLE, matches[fingerprint])["uuid"]
    except SystemExit:
        raise Blocked("Invalid or expired App Store provisioning profile") from None
    require(re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", uuid), "Invalid UUID")
    prefix = p["ApplicationIdentifierPrefix"][0]
    entitlements(p["Entitlements"], team, prefix, profile=True)
    require(raw == profile.read_bytes(), "Profile changed during preflight")
    return dict(team=team, prefix=prefix, uuid=uuid, identity=fingerprint,
                certificate=matches[fingerprint], profile=raw)


def options(signer):
    return {"method": "app-store-connect", "destination": "export",
            "testFlightInternalTestingOnly": False, "signingStyle": "manual",
            "signingCertificate": signer["identity"], "teamID": signer["team"],
            "provisioningProfiles": {BUNDLE: signer["uuid"]},
            "manageAppVersionAndBuildNumber": False, "stripSwiftSymbols": True}


def validate_app(directory, signer, inputs, urls):
    apps = list(directory.glob("*.app"))
    require(len(apps) == 1 and apps[0].name == "Console.app" and not apps[0].is_symlink(),
            "Expected one Console host")
    app = apps[0]
    run(["codesign", "--verify", "--strict", "--deep", app])
    signed = run(["codesign", "-d", "--entitlements", "-", "--xml", app])
    entitlements(plistlib.loads(signed), signer["team"], signer["prefix"])
    with tempfile.TemporaryDirectory() as d:
        run(["codesign", "-d", "--extract-certificates", app.resolve()], cwd=d)
        require(read(Path(d) / "codesign0") == signer["certificate"], "Different signing certificate")
    require(read(app / "embedded.mobileprovision", 4 * 1024 * 1024) == signer["profile"], "Profile mismatch")
    info = plistlib.loads(read(app / "Info.plist"))
    require(not any(app.rglob("*.appex")) and "ASCredentialProviderExtensionCapabilities" not in info
            and info["CFBundleIdentifier"] == BUNDLE and info["CFBundleDisplayName"] == "Spider Messenger"
            and info["CFBundleVersion"] == inputs["build_number"]
            and info["CFBundleShortVersionString"] == inputs["version"]
            and all(type(info.get(k)) is type(v) and info[k] == v for k, v in urls.items()), "Unexpected signed product or service URLs")
    if "artwork_sha256" in inputs:
        require(release_artwork.verify_app(app) == inputs["artwork_sha256"], "Unapproved artwork in signed app")
    require(digest(read(app / NETWORK)) == inputs["network_sha256"], "Bundled network changed")
    require(plistlib.loads(read(app / "PrivacyInfo.xcprivacy")) ==
            plistlib.loads(read(ROOT / "Console/Resources/PrivacyInfo.xcprivacy")), "Privacy manifest mismatch")


def stage(root, manifest, urls, signer):
    # No local untracked sources or existing Xcode projects enter the build.
    for name, expected in manifest["sha256"].items():
        data = (ROOT / name).read_bytes()
        require(digest(data) == expected, "Source changed after preflight")
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    info = root / "Config/Console-Info.plist"
    info.write_bytes(plistlib.dumps({**plistlib.loads(read(info)), **urls}))
    spec = root / "project.yml"
    anchor = "        CODE_SIGN_STYLE: Automatic\n        CODE_SIGN_ENTITLEMENTS: Config/Console.entitlements"
    source = spec.read_text()
    require(source.count(anchor) == 1, "Console target signing settings changed")
    manual = ["CODE_SIGN_STYLE: Manual", f'DEVELOPMENT_TEAM: "{signer["team"]}"',
              f'CODE_SIGN_IDENTITY: "{signer["identity"]}"',
              f'PROVISIONING_PROFILE_SPECIFIER: "{signer["uuid"]}"',
              "CODE_SIGN_ENTITLEMENTS: Config/Console.entitlements"]
    spec.write_text(source.replace(anchor, "\n".join("        " + line for line in manual)))


def build(output, manifest, signer, inputs, urls, network_bytes, approved=None):
    require(output and not output.is_symlink() and output.resolve() != ROOT and ROOT not in output.resolve().parents,
            "Use a new output directory outside the repository")
    out = output.resolve()
    out.mkdir(mode=0o700, exist_ok=False)
    with tempfile.TemporaryDirectory(dir=out) as temp:
        work = Path(temp)
        root = work / "src"
        stage(root, manifest, urls, signer)
        if approved is not None:
            require(release_artwork.stage_artwork(root) == inputs["artwork_sha256"], "Staged artwork mismatch")
            generated = public_network.activate(root, approved, network_bytes)
            require(generated == inputs["network_sources"], "Staged network differs from reviewed policy")
        elif (root / public_network.CONFIG).is_file():
            raise Blocked("Public network approval missing")
        config = work / NETWORK
        config.write_bytes(network_bytes)
        archive = work / "Console.xcarchive"
        export = work / "export"

        def invoke(*args):
            run(args, cwd=root, quiet=False)

        # Reuse only the pinned native linker/spec generator. Channel selection
        # is made in the local export plist, never in the TestFlight workflow.
        invoke(sys.executable, BUILDER, "--platform", "device", "--prepare-testflight",
               "--network-config", config)
        invoke("xcodegen", "generate", "--spec", ".messenger-testflight.yml")
        invoke("xcodebuild", "-project", "Console.xcodeproj", "-scheme", "Console",
               "-configuration", "Release", "-destination", "generic/platform=iOS",
               "-archivePath", archive, "-derivedDataPath", work / "DerivedData",
               "-clonedSourcePackagesDirPath", work / "Packages",
               "CURRENT_PROJECT_VERSION=" + inputs["build_number"], "SUPPORTS_MACCATALYST=NO",
               "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES", "archive")
        validate_app(archive / "Products/Applications", signer, inputs, urls)
        plist = work / "ExportOptions.plist"
        plist.write_bytes(plistlib.dumps(options(signer)))
        invoke("xcodebuild", "-exportArchive", "-archivePath", archive,
               "-exportPath", export, "-exportOptionsPlist", plist)
        packages = list(export.glob("*.ipa"))
        require(len(packages) == 1 and not packages[0].is_symlink(), "Expected one IPA")
        invoke("ditto", "-x", "-k", packages[0], work / "unpacked")
        validate_app(work / "unpacked/Payload", signer, inputs, urls)
        sha = hashlib.sha256()
        with packages[0].open("rb") as package:
            for block in iter(lambda: package.read(1024 * 1024), b""):
                sha.update(block)
        if approved is not None:
            public_network.check_staged(root, inputs["network_sources"], approved)
        record = dict(inputs, ipa_sha256=sha.hexdigest(), uploaded=False)
        archive.rename(out / archive.name)
        packages[0].rename(out / "Console.ipa")
        (out / "build.json").write_text(json.dumps(record, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", choices=["check", "build"], default="check")
    for name in ("services", "network-config", "network-approval", "evidence", "profile", "output"):
        parser.add_argument("--" + name, type=Path)
    parser.add_argument("--team-id", default="")
    parser.add_argument("--build-number", default="")
    args = parser.parse_args()
    failures = {}
    inputs = {"build_number": args.build_number, "team_id": args.team_id, "bundle_id": BUNDLE}

    def check(key, operation):
        try:
            return operation()
        except (Blocked, public_network.Refused) as error:
            failures[key] = str(error)
        except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError,
                RecursionError, ExpatError, plistlib.InvalidFileException) as error:
            failures[key] = f"Invalid or unavailable input ({type(error).__name__})"

    def source():
        raw = read(ROOT / MANIFEST)
        manifest = decode(raw)
        require(not verify(ROOT, manifest), "Run ci/verify_production_snapshot.py and review differences")
        inputs["source_manifest_sha256"] = digest(raw)
        version = re.findall(r'^\s*MARKETING_VERSION:\s*"([0-9]+(?:\.[0-9]+){1,2})"\s*$',
                             (ROOT / "project.yml").read_text(), re.M)
        require(len(version) == 1, "Ambiguous marketing version")
        inputs["version"] = version[0]
        return manifest

    def policy():
        require(manifest is not None, "Source validation required before network approval")
        pin = public_network.load_authority(ROOT, manifest)
        require(args.network_approval, "Missing signed operator approval")
        return pin

    def rights():
        reports = license_audit.verify()
        inputs["license_inventory_sha256"] = digest(read(license_audit.DOCS / "review.json"))
        unresolved = sorted({name for info in reports.values()
                             for key in ("copyleft", "missing") for name in info[key]})
        require(not unresolved, "Review distribution terms and notices before release: " + ", ".join(unresolved))

    def public_documents():
        onboarding = ROOT / "Console/Features/Onboarding"
        policy = (onboarding / "SpiderGenesisPolicy.swift").read_text()
        require(re.search(r'static let legalVersion = "public-[^"]+"', policy)
                and "internal testing terms" not in (onboarding / "SpiderLegalView.swift").read_text()
                and "test network registry" not in (onboarding / "WalletOnboardingView.swift").read_text(),
                "Replace pilot disclosures with operator-approved public terms, privacy and network consent")

    def config():
        raw = read(args.network_config, 128 * 1024)
        inputs["network_sha256"] = digest(raw)
        require(authority is not None, "Independently pinned network authority missing")
        proof = read(args.network_approval, 4096)
        approved = public_network.authorize(manifest, authority, raw, proof, inputs["source_manifest_sha256"])
        inputs["network_approval_sha256"] = digest(proof)
        inputs["network_sources"] = network(raw, approved)
        return raw, approved

    def service_urls():
        raw = read(args.services, 16 * 1024)
        inputs["services_sha256"] = digest(raw)
        return services(raw, public=True)

    def apple():
        require(platform.system() == "Darwin" and all(shutil.which(t) for t in TOOLS.split()),
                "Missing macOS/Xcode or native build tools")
        run(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"])

    manifest = check("source", source)
    check("repo", lambda: run([sys.executable, "ci/verify_repo.py"]))
    check("release", lambda: require(subprocess.run([sys.executable, "ci/messenger_release_status.py"],
                                                    cwd=ROOT, capture_output=True).returncode == 0,
                                     "ci/messenger_release_status.py still blocks release"))
    authority = check("network_policy", policy)
    inputs["artwork_sha256"] = check("artwork", release_artwork.verify_source)
    check("licenses", rights)
    check("documents", public_documents)
    check("apple", apple)
    check("build_number", lambda: require(re.fullmatch("[1-9][0-9]*", args.build_number),
                                         "Supply a new numeric build number"))
    network_result = check("network", config)
    urls = check("services", service_urls)
    signer = check("signing", lambda: signing(args.profile, args.team_id))
    check("device_quality", lambda: device_quality(args.evidence, inputs))
    check("evidence", lambda: review(args.evidence, inputs))
    if args.action == "build" and not failures:
        check("archive_export", lambda: build(args.output, manifest, signer, inputs, urls, *network_result))
    status = "BLOCKED" if failures else ("EXPORTED" if args.action == "build" else "CHECKS_PASSED")
    print(json.dumps(dict(status=status, failed=failures, inputs=inputs, uploaded=False), indent=2))
    return 2 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
