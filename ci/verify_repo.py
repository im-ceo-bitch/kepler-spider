#!/usr/bin/env python3
"""Platform-independent static integrity checks before invoking Xcode."""
import json
from pathlib import Path
import plistlib
import sys
import re

ROOT = Path(__file__).resolve().parent.parent


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"REPO CHECK FAILED: {message}")


def main() -> None:
    plist = plistlib.loads((ROOT / "Config/Console-Info.plist").read_bytes())
    require(plist.get("CFBundleDisplayName") == "Spider Messenger", "wrong app display name")
    require(plist.get("NSFaceIDUsageDescription"), "missing Face ID usage description")
    require((ROOT / "project.yml").exists(), "missing XcodeGen spec")
    project = (ROOT / "project.yml").read_text(encoding="utf-8")
    require(re.search(r"^\s*PRODUCT_BUNDLE_IDENTIFIER:\s*com\.spyder\.wallet\s*$", project, re.M) is not None,
            "project.yml must use com.spyder.wallet")
    require("com.console.beta" not in project, "old Console Bundle ID still present in project.yml")
    require((ROOT / "Console/ConsoleApp.swift").exists(), "missing SwiftUI app entry point")
    require((ROOT / "Console/Security/WalletVault.swift").exists(), "missing Keychain implementation")
    swift_files = list((ROOT / "Console").rglob("*.swift"))
    require(len(swift_files) >= 10, "incomplete SwiftUI source tree")
    for source in swift_files:
        data = source.read_text(encoding="utf-8")
        require("\x00" not in data, f"NUL byte in {source.relative_to(ROOT)}")
        require('SecureField("12 или 24 слова, через пробел", text: $importText, axis:' not in data,
                f"unsupported SecureField multiline initializer in {source.relative_to(ROOT)}")
    root = (ROOT / "Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift").read_text()
    require(root.count(".tabItem") == 4, "expected Chats, Contacts, Spider Pass and Spider ID; Calls must remain hidden until implemented")
    tags = [root.find(".tag(WalletTab." + tab + ")") for tab in ("chats", "contacts", "vault", "identity")]
    require(all(x >= 0 for x in tags) and tags == sorted(tags), "wrong Messenger navigation order")
    require("WalletTab.wallet" not in root, "financial tab present")
    for rel in ("Console/Features/Wallet", "Console/WalletCore", "Console/SpyderPay", "Console/SpiderDevnet", "Packages/WalletCore", "Packages/SpyderPayKit", "server"):
        require(not (ROOT / rel).exists(), "financial component remains: " + rel)
    require(not re.search(r"(?m)^\s*- package: (WalletCore|SpyderPayKit)\b", project), "financial package linked")
    require(not any(k.startswith("SpyderPay") for k in plist), "payment settings remain")
    # Host-only release: preserve existing vault storage and APNs, without extension targets.
    group = "group.com.spyder.wallet.id"
    key_group = "$(AppIdentifierPrefix)com.spyder.wallet.id"
    entitlements = plistlib.loads((ROOT / "Config/Console.entitlements").read_bytes())
    require(group in entitlements.get("com.apple.security.application-groups", []), "missing Spyder ID App Group")
    require(key_group in entitlements.get("keychain-access-groups", []), "missing Spyder ID Keychain group")
    require("$(AppIdentifierPrefix)com.spyder.wallet" in entitlements.get("keychain-access-groups", []), "missing wallet Keychain group")
    require(entitlements.get("aps-environment") == "production", "missing production APNs entitlement")
    require("com.apple.developer.authentication-services.autofill-credential-provider" not in entitlements, "unexpected AutoFill entitlement")
    require("ASCredentialProviderExtensionCapabilities" not in plist, "unexpected AutoFill capability")
    target = re.search(r"^  Console:\s*\n(.*?)(?=^  \w+:\s*$|\Z)", project, re.M | re.S)
    require(target is not None and "path: Shared/SpyderID" in target[1], "missing host Spyder ID sources")
    require(not re.search(r"(?m)^  Spyder(?:AutoFill|Safari|Share):|^\s*- target: Spyder(?:AutoFill|Safari|Share)\s*$", project), "unexpected embedded extension")
    print("Host-only target and preserved storage entitlement checks passed.")
    catalog = ROOT / "Console/Resources/Assets.xcassets"
    count = 0
    for json_path in catalog.rglob("Contents.json"):
        count += 1
        content = json.loads(json_path.read_text(encoding="utf-8"))
        for record in content.get("images", []):
            filename = record.get("filename")
            if filename:
                require((json_path.parent / filename).is_file(), f"missing asset {filename} in {json_path}")
        for record in content.get("colors", []):
            require("color" in record, f"invalid color asset in {json_path}")
    require(count > 0, "missing asset catalog")
    print(f"Static integrity checks passed: {len(swift_files)} Swift files, {count} asset manifests, app plist and non-financial target.")


if __name__ == "__main__":
    main()
