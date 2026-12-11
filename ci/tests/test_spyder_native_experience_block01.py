"""Native Experience 3.0 Block 01: source-level contracts and Apple SDK gate.
No simulator or physical-device validation is implied by these tests.
"""
from pathlib import Path
import platform
import plistlib
import subprocess
import unittest
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


class NativeExperienceBlock01(unittest.TestCase):
    def test_tab_policy_keeps_existing_routes_and_private_lifecycle(self):
        root = read("Console/WalletRootView.swift")
        self.assertEqual(root.count(".tabItem { Label("), 4)
        for token in ("TabView(selection: $selectedTab)",
                      "NavigationStack(path: $walletPath)",
                      "NavigationStack(path: $networkPath)",
                      "selectedTab == .chats && networkPath.isEmpty && presented == nil && !showingLinkInvite",
                      "SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, onRootAvailability:",
                      "if tab != .vault { passRequest = nil; passStore.lock() }",
                      "payModel.lock(); requestedCards = false; platform = .wallet",
                      "passRequest = nil; passStore.lock()",
                      "openChatAfterNotificationIfNeeded()", "openWalletNotificationIfNeeded()"):
            self.assertIn(token, root)
        self.assertNotIn(".toolbarBackground(", root)
        self.assertNotIn(".tint(WalletTheme.accentText)", root)
        self.assertNotIn("UIDesignRequiresCompatibility", plistlib.loads((ROOT / "Config/Console-Info.plist").read_bytes()))

    def test_native_glass_accessibility_and_fallback(self):
        design = read("Console/Design/SpyderNativeExperience.swift")
        for token in ("if #available(iOS 26.0, *)", ".tabBarMinimizeBehavior(", ".onScrollDown : .never",
                      "!reduceMotion && !dynamicTypeSize.isAccessibilitySize && horizontalSizeClass == .compact",
                      "GlassEffectContainer(spacing: spacing)", ".glassEffect(.regular.interactive(interactive && isEnabled)",
                      "accessibilityReduceTransparency", "!reduceTransparency", "WalletTheme.surface, in: Capsule()",
                      "content.padding(.horizontal, horizontalInset)", ".background(WalletTheme.canvas)"):
            self.assertIn(token, design)
        for forbidden in ("UIAppearance", "CIFilter", "Metal", "NSClassFromString"):
            # Inspect code, not explanatory comments.
            self.assertNotIn(forbidden, "\n".join(x for x in design.splitlines() if not x.lstrip().startswith("//")))

    def test_shared_controls_do_not_replace_feature_callbacks(self):
        chat = read("Console/Features/Chats/ChatDetailView.swift")
        vault = read("Console/Features/SpyderID/SpyderVaultChatView.swift")
        wallet = read("Console/Features/Wallet/WalletHomeView.swift")
        for view in (chat,):
            self.assertIn("SpyderNativeComposer", view)
            self.assertIn(".spyderControlGlass(interactive: false)", view)
            self.assertNotIn(".glassEffect(", view)
            self.assertIn(".safeAreaInset(edge: .bottom", view)
        self.assertIn("NativeComposerHost(focused: focused)", vault)
        self.assertIn("NativeComposer(text: $draft", vault)
        self.assertIn("c.privateInput = true", vault)
        self.assertIn("await chat.sendMessage(to: contact.id, text: text, clientID: id, requiredEpoch: epoch)", chat)
        self.assertIn(".disabled(!canSend)", chat)
        self.assertIn(".privacySensitive().modifier(SIDPrivacyShield())", vault)
        self.assertIn("if !open { clear() }", vault)
        self.assertIn("SpyderNativeControlGroup(spacing: 8)", wallet)
        for token in ("chooseSendAsset = true", "onAction(.receive)", "openNetworks(preview: true)", "action: onActivity"):
            self.assertIn(token, wallet)

    def test_preserved_native_navigation_and_search(self):
        for path, token in (("Console/WalletRootView.swift", 'SpyderRootHeader(title: "Кошелёк"'),
                            ("Console/Features/Chats/ChatsHomeView.swift", '.searchable(text: $search'),
                            ("Console/Features/Settings/WalletSettingsView.swift", '"Настройки кошелька" : "Spider ID"'),
                            ("Console/Features/SpyderID/SpyderIDVisualPreview.swift", 'SpyderRootInlineHeader(title: "Сейф"')):
            self.assertIn(token, read(path))
        self.assertIn('deploymentTarget: "17.0"', read("project.yml"))
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet', read("project.yml"))

    def test_vault_search_localization_is_supplied_by_feature(self):
        design = read("Console/Design/SpyderNativeExperience.swift")
        self.assertNotIn("sidText(", design)
        self.assertIn("let clearAccessibilityLabel: String", design)
        self.assertIn(".accessibilityLabel(clearAccessibilityLabel)", design)
        vault = read("Console/Features/SpyderID/SpyderIDVisualPreview.swift")
        self.assertEqual(vault.count('clearAccessibilityLabel: sidText("Очистить поиск", "Clear search")'), 2)

    @unittest.skipUnless(platform.system() == "Darwin", "Apple iOS SDK unavailable on this host")
    def test_foundation_against_apple_sdk(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True, timeout=30).strip()
        with tempfile.TemporaryDirectory() as modules:
            command = ["xcrun", "--sdk", "iphoneos", "swiftc", "-swift-version", "5", "-target", "arm64-apple-ios17.0", "-sdk", sdk]
            sources = sorted((ROOT / "Packages/NativeComposerKit/Sources/NativeComposerKit").glob("*.swift"))
            build = subprocess.run(command + ["-emit-module", "-module-name", "NativeComposerKit", "-emit-module-path", str(Path(modules) / "NativeComposerKit.swiftmodule")] + [str(p) for p in sources], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run(command + ["-I", modules, "-typecheck", str(ROOT / "Console/Design/WalletTheme.swift"), str(ROOT / "Console/Design/SpyderNativeExperience.swift")], capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
