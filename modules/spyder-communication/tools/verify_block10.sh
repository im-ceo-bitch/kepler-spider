#!/usr/bin/env bash
# This script verifies a candidate; it never enables the new backend or uploads anything.
set -euo pipefail
cd "$(dirname "$0")/../../.."
mode="${1:-local}"
case "$mode" in local|rust|release) ;; *) echo 'Usage: verify_block10.sh [local|rust|release]' >&2; exit 64;; esac
# Verify the actual files Cargo will compile, not the uploaded ZIP or misplaced paths.
python3 - <<'PYVERIFY'
import hashlib, json
from pathlib import Path
manifest = json.loads(Path('docs/messenger/block10/ci-recovery-sha256.json').read_text())
snapshot = json.loads(Path('docs/messenger/native-cutover/supplied-snapshot.json').read_text())['recovery_overrides']
assert set(snapshot) <= set(manifest)
blocks = [json.loads(Path(f'docs/messenger/{stage}/source-delta.json').read_text()) for stage in ('direct-network','mailbox-network','push-media','production-security')]
errors=[]
expected=dict(manifest)
for name,row in snapshot.items():
    if row['previous_expected']!=expected[name]: errors.append(name+' wrong supplied snapshot baseline')
    expected[name]=row['supplied_sha256']
for index,block in enumerate(blocks,2):
    for name,row in block.items():
        if name in expected and expected[name]!=row['before']: errors.append(f'{name} wrong Block {index:02} baseline')
        expected[name]=row['after']
# Preserve the previous recovery ledger; verify the wallet-specific supersession.
wallet = json.loads(Path('docs/messenger/wallet-integration/source-delta.json').read_text())
for name in set(wallet) & set(expected):
    row = wallet[name]
    if row['before'] != expected[name]: errors.append(name+' wrong wallet integration baseline')
    expected[name] = row['after']
for name,digest in expected.items():
    path=Path(name)
    actual=hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() and not path.is_symlink() else None
    if actual!=digest: errors.append(f'{name} expected={digest} actual={actual}')
    else: print('Verified source:',name,actual)
if errors:
    raise SystemExit('PATCH NOT APPLIED TO EXPECTED PATHS:\n' + '\n'.join(errors))
PYVERIFY
python3 ci/verify_messenger_block09.py
python3 modules/spyder-communication/tools/test_mailbox_plan.py
python3 modules/spyder-communication/tools/test_push_sql.py
python3 modules/spyder-communication/tools/test_production_security.py
python3 modules/spyder-communication/tools/verify_media_vector.py
python3 ci/verify_repo.py
for suite in test_wallet_installation_session.py test_wallet_authentication_cleanup.py test_spyder_onboarding_v2.py test_spyder_personal_binding.py test_spyder_design_rules_p1.py test_spyder_pass_account.py test_spyder_pass_block01.py test_spyder_messenger_session.py; do
  python3 -m unittest discover -s ci/tests -p "$suite"
done
swiftc -parse Console/Security/WalletVault.swift Console/Security/WalletSessionPolicy.swift Console/Features/Onboarding/WalletOnboardingView.swift
node --test server/test/*.mjs tests/*.test.mjs MessageChain/tests/*.test.mjs docs/messenger/block01/legacy-characterization.test.mjs
command -v swiftc >/dev/null || { echo 'BLOCKED: swiftc unavailable' >&2; exit 2; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
verify_swift_variant() {
  swiftc "$@" Console/ChatLive/SpyderMessengerCutoverPolicy.swift modules/spyder-communication/tests/apple/CutoverPolicyTests.swift -o "$tmp/cutover"
  "$tmp/cutover"
  swiftc -parse "$@" Console/ChatLive/SpyderMessengerSessionPolicy.swift Console/Features/Chats/SpyderCandidateChatsRoot.swift Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift Console/WalletRootView.swift Console/Features/Chats/SpyderMessengerHistoryView.swift Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderChatService.swift Console/ConsoleApp.swift Console/Features/Chats/{ChatDetailView,ChatsHomeView,SpyderConversationModels,SpyderInvitePage}.swift
}
verify_swift_variant
verify_swift_variant -D SPYDER_MESSENGER_V2
for version in 5 6; do
  swiftc -warnings-as-errors -swift-version "$version" Console/Security/WalletSessionPolicy.swift Console/ChatLive/SpyderMessengerSessionPolicy.swift ci/tests/spyder_messenger_session_driver.swift -o "$tmp/messenger-session"
  "$tmp/messenger-session"
done
swiftc modules/spyder-communication/apple/SpyderCallPolicy.swift modules/spyder-communication/tests/apple/CallPolicyTests.swift -o "$tmp/calls"
"$tmp/calls"
swiftc modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift modules/spyder-light-node/tests/apple/CheckpointPolicyTests.swift -o "$tmp/checkpoint"
"$tmp/checkpoint"
swiftc -parse modules/spyder-light-node/apple/SpyderCheckpointKeychain.swift modules/spyder-communication/apple/SpyderCallKitAdapter.swift modules/spyder-communication/apple/SpyderWebRTCAdapter.swift
# Exercise the Swift boundary with a test-only C double; never link this into Wallet.
clang -c -I modules/spyder-communication/include modules/spyder-communication/tests/apple/NativeHostBridgeStub.c -o "$tmp/native-stub.o"
swiftc -swift-version 6 -I modules/spyder-communication/include modules/spyder-communication/apple/SpyderNativeHost.swift modules/spyder-communication/tests/apple/NativeHostBridgeTests.swift "$tmp/native-stub.o" -o "$tmp/native-bridge"
"$tmp/native-bridge"
# Test the actual app-side provider with extracted production model declarations.
python3 modules/spyder-communication/tools/verify_wallet_provider.py "$tmp/wallet-models.swift"
provider_sources=("$tmp/wallet-models.swift" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderMessengerCutoverPolicy.swift Console/ChatLive/SpyderNativeWalletBackend.swift Console/ChatLive/SpyderIdentityProofSync.swift Console/ChatLive/SpyderPeerDirectory.swift)
swiftc -warnings-as-errors -swift-version 5 -typecheck "${provider_sources[@]}"
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 -I modules/spyder-communication/include -typecheck "${provider_sources[@]}" modules/spyder-communication/apple/SpyderNativeHost.swift modules/spyder-communication/apple/SpyderWalletNativeChannel.swift
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 "${provider_sources[@]}" modules/spyder-communication/tests/apple/NativeWalletBackendTests.swift -o "$tmp/wallet-provider"
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 "${provider_sources[@]}" modules/spyder-communication/tests/apple/ProvisioningLifecycleTests.swift -o "$tmp/provisioning-lifecycle"
"$tmp/provisioning-lifecycle"
swiftc -warnings-as-errors -swift-version 6 "${provider_sources[@]}" modules/spyder-communication/tests/apple/ProvisioningLifecycleTests.swift -o "$tmp/provisioning-disabled"
"$tmp/provisioning-disabled"
python3 modules/spyder-communication/tools/test_apple_candidate.py
"$tmp/wallet-provider"
swiftc -warnings-as-errors -swift-version 6 "${provider_sources[@]}" modules/spyder-communication/tests/apple/PeerDirectoryTests.swift -o "$tmp/peer-directory"
"$tmp/peer-directory"
# Test the foreground signaling coordinator and both Wallet compilation modes.
call_sources=(modules/spyder-communication/apple/SpyderForegroundCalls.swift)
swiftc -warnings-as-errors -swift-version 5 -typecheck "${call_sources[@]}"
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 -D SPYDER_MESSENGER_CALLS -typecheck "${provider_sources[@]}" "${call_sources[@]}"
swiftc -warnings-as-errors -swift-version 6 "${call_sources[@]}" modules/spyder-communication/tests/apple/ForegroundCallTests.swift -o "$tmp/foreground-calls"
"$tmp/foreground-calls"
# Test proof synchronization and cross-language canonical binding with actual production code.
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderIdentityProofSync.swift Packages/SpyderCore/Sources/SpyderCore/CommunicationDeviceBinding.swift modules/spyder-communication/tests/apple/IdentityProvisioningTests.swift -o "$tmp/identity-provisioning"
"$tmp/identity-provisioning" modules/spyder-communication/test-vectors/binding-v1.json
# Security is available on Apple runners only. Include the actual production
# provider declarations here so the contact-hint Keychain adapter can resolve
# SpyderKnownPeerStore; a Linux-only check otherwise hides this dependency.
swiftc -warnings-as-errors -swift-version 6 -I modules/spyder-communication/include -typecheck "${provider_sources[@]}" modules/spyder-communication/apple/SpyderMessengerKeyMaterial.swift modules/spyder-communication/apple/SpyderMessengerKeychain.swift
swiftc -parse Packages/SpyderCore/Sources/SpyderCore/LocalIdentityStore.swift
# Verify the pinned configuration and checkpoint restore contract on every run.
swiftc -warnings-as-errors -swift-version 6 modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift modules/spyder-communication/apple/SpyderMessengerNetworkConfig.swift modules/spyder-communication/tests/apple/NetworkConfigTests.swift -o "$tmp/network-config"
swiftc -warnings-as-errors -swift-version 6 Packages/SpyderCore/Sources/SpyderCore/IdentityNetworkOperation.swift modules/spyder-communication/tests/apple/IdentityNetworkOperationTests.swift -o "$tmp/account-operation"
"$tmp/account-operation"
swiftc -parse -D SPYDER_MESSENGER_V2 Console/Features/SpyderID/SpyderNetworkIdentityPanel.swift Console/Features/SpyderID/SpyderUnifiedIdentityView.swift modules/spyder-communication/apple/SpyderAccountNetwork.swift Packages/SpyderCore/Sources/SpyderCore/LocalIdentityStore.swift
"$tmp/network-config"
swiftc -parse -D SPYDER_MESSENGER_V2 modules/spyder-communication/apple/SpyderMessengerStartup.swift modules/spyder-communication/apple/SpyderWalletIdentityBootstrap.swift
if [[ "$mode" == local ]]; then
  echo 'PASS local checks only; no Rust, Apple SDK build, or release approval'; exit 0
fi
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable' >&2; exit 2; }
export CARGO_TERM_COLOR=never
# Collect independent compilation/test failures without masking any failure.
# Run commands directly so errors remain visible in GitHub Actions logs.
failed=0
run_check() {
  local label="$1"; shift
  echo "::group::$label"
  if "$@"; then
    echo "PASS: $label"
  else
    local rc=$?
    echo "::error::FAIL: $label (exit $rc)"
    failed=1
  fi
  echo '::endgroup::'
}
run_check 'Light Node chain' cargo test --manifest-path modules/spyder-light-node/chain/Cargo.toml --locked --all-targets
run_check 'Light Node FFI' cargo test --manifest-path modules/spyder-light-node/ffi/Cargo.toml --locked --all-targets
manifest=modules/spyder-communication/Cargo.toml
if [[ ! -f modules/spyder-communication/Cargo.lock ]]; then
  if [[ "$mode" == release ]]; then
    echo 'BLOCKED: no reviewed communication Cargo.lock' >&2
    exit 2
  fi
  echo 'RESEARCH: resolving dependencies; review and commit Cargo.lock before release'
  cargo generate-lockfile --manifest-path "$manifest" || exit $?
fi
run_check 'Communication core (no transport)' cargo test --manifest-path "$manifest" --locked --no-default-features --all-targets
run_check 'Communication transport' cargo test --manifest-path "$manifest" --locked --all-targets
run_check 'Signal laboratory' cargo test --manifest-path "$manifest" --locked --no-default-features --features signal-lab --all-targets
run_check 'MLS laboratory' cargo test --manifest-path "$manifest" --locked --no-default-features --features mls-lab --all-targets
run_check 'Communication all features' cargo test --manifest-path "$manifest" --locked --all-features --all-targets
run_check 'Communication all features build' cargo build --manifest-path "$manifest" --locked --all-features --all-targets
# The existing candidate workflow now also exercises real Apple compilation and
# linking, rather than stopping at test-only Swift adapters. Run only on its
# macOS runner and only after the Rust matrix succeeds. No publication.
if [[ "$failed" == 0 && "${GITHUB_ACTIONS:-}" == true && "$(uname -s)" == Darwin ]]; then
  if ! command -v xcodegen >/dev/null; then run_check 'Install XcodeGen' brew install xcodegen; fi
  if [[ "$failed" == 0 ]]; then run_check 'Apple device candidate compile/link' python3 modules/spyder-communication/tools/build_apple_candidate.py --platform device; fi
fi
if [[ "$failed" != 0 ]]; then
  echo 'FAIL: one or more candidate checks failed; see all groups above.' >&2
  exit 1
fi
if [[ "$mode" == rust ]]; then echo 'PASS candidate verification (see executed groups); NOT a release approval'; exit 0; fi
# This revision is intentionally non-releasable. A future implementation must
# replace this hard stop with a checked acceptance process tied to the exact build.
python3 ci/messenger_release_status.py
