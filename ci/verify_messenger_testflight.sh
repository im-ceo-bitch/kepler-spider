#!/usr/bin/env bash
# Independent verification of current Messenger target, not historical wallet manifests.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-local}
module=modules/spyder-communication
chain=modules/spyder-light-node/chain
python3 ci/verify_production_snapshot.py
if [[ "$mode" == rust ]]; then
  command -v cargo >/dev/null || { echo "BLOCKED: Cargo unavailable" >&2; exit 2; }
  cargo check --manifest-path "$chain/Cargo.toml" --locked --no-default-features --lib
  cargo test --manifest-path modules/spyder-light-node/ffi/Cargo.toml --locked --lib
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab --lib
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab,server-fixtures --test binding
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab --tests
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport --bin spyder-push
  if [[ "$(uname -s)" == Linux ]]; then
    cargo test --manifest-path "$chain/Cargo.toml" --locked --lib bft_runtime::pilot
    cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,server-fixtures --bin spyder-directory --bin spyder-probe
    cargo build --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,pilot-validator --bins
    cargo build --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,server-fixtures --example pilot-fixture
    python3 -B deploy/messenger/pilot_smoke.py --bin-dir "${CARGO_TARGET_DIR:-$module/target}/debug"
  fi
  exit 0
fi
[[ "$mode" == local ]] || { echo 'Usage: verify_messenger_testflight.sh [local|rust]'; exit 64; }
python3 ci/verify_repo.py
python3 "$module/tools/test_apple_candidate.py"
python3 "$module/tools/test_mailbox_plan.py"
python3 "$module/tools/verify_mailbox_sql.py"
python3 deploy/messenger/test_inventory.py
python3 deploy/messenger/test_provision_batch.py
python3 -B deploy/messenger/test_pilot_load.py
python3 -B -m unittest discover -s ci/tests -p test_spyder_device_quality.py
python3 -B -m unittest discover -s ci/tests -p test_spyder_testflight07.py
python3 -m unittest discover -s ci/tests -p test_spider_genesis.py
python3 -m unittest discover -s ci/tests -p test_universal_identity_block01.py
python3 -m unittest discover -s ci/tests -p test_universal_auth_block02.py
python3 -m unittest discover -s ci/tests -p test_identity_experience_block03.py
python3 -m unittest discover -s ci/tests -p test_spaces_block04.py
python3 -m unittest discover -s ci/tests -p test_cards_block05.py
python3 -m unittest discover -s ci/tests -p test_signature_block06.py
python3 -m unittest discover -s ci/tests -p test_preservation_block07.py
python3 -m unittest discover -s ci/tests -p test_platform_release_block08.py
python3 -m unittest discover -s ci/tests -p test_spider_block07.py
python3 -m unittest discover -s ci/tests -p test_spider_block08.py
python3 "$module/tools/test_push_sql.py"
python3 "$module/tools/test_production_security.py"
if [[ "$(uname -s)" == Darwin ]]; then
  export SPYDER_SODIUM_LIBRARY="$(brew --prefix libsodium)/lib/libsodium.dylib"
fi
python3 "$module/tools/verify_media_vector.py"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
swiftc -D SPYDER_MESSENGER_V2 Console/ChatLive/SpyderMessengerCutoverPolicy.swift "$module/tests/apple/CutoverPolicyTests.swift" -o "$tmp/cutover"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderMessengerCutoverPolicy.swift Console/Features/Chats/SpyderInviteLink.swift "$module/tests/apple/IdentityInviteTests.swift" -o "$tmp/identity-invite"
"$tmp/identity-invite"
"$tmp/cutover"
swiftc -warnings-as-errors -swift-version 6 modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift "$module/apple/SpyderMessengerNetworkConfig.swift" "$module/tests/apple/NetworkConfigTests.swift" -o "$tmp/network-config"
"$tmp/network-config"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderIdentityProofSync.swift Packages/SpyderCore/Sources/SpyderCore/CommunicationDeviceBinding.swift "$module/tests/apple/IdentityProvisioningTests.swift" -o "$tmp/identity"
"$tmp/identity" "$module/test-vectors/binding-v1.json"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderRecoveryPolicy.swift "$module/tests/apple/PathRecoveryTests.swift" -o "$tmp/path-recovery"
"$tmp/path-recovery"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderRecoveryPolicy.swift "$module/tests/apple/NotificationWakeTests.swift" -o "$tmp/notification-wake"
"$tmp/notification-wake"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderPushSubscription.swift Console/ChatLive/SpyderPushDelivery.swift "$module/tests/apple/PushSubscriptionLifecycleTests.swift" -o "$tmp/push-lifecycle"
"$tmp/push-lifecycle"
python3 "$module/tools/verify_wallet_provider.py" "$tmp/wallet-models.swift"
provider=("$tmp/wallet-models.swift" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderMessengerCutoverPolicy.swift Console/ChatLive/SpyderNativeWalletBackend.swift Console/ChatLive/SpyderIdentityProofSync.swift Console/ChatLive/SpyderPeerDirectory.swift)
for suite in NativeWalletBackendTests ProvisioningLifecycleTests PeerDirectoryTests; do
  swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 "${provider[@]}" "$module/tests/apple/$suite.swift" -o "$tmp/$suite"
  "$tmp/$suite"
done
# Calls remain disabled until the actual WebRTC/CallKit build and live tests.
swiftc -warnings-as-errors -swift-version 6 "$module/apple/SpyderCallPolicy.swift" "$module/tests/apple/CallPolicyTests.swift" -o "$tmp/call-policy"
"$tmp/call-policy"
swiftc -warnings-as-errors -swift-version 6 "$module/apple/SpyderForegroundCalls.swift" "$module/tests/apple/ForegroundCallTests.swift" -o "$tmp/call-foreground"
"$tmp/call-foreground"
# Keep portable boundary checks from the historical candidate verifier.
clang -c -I "$module/include" "$module/tests/apple/NativeHostBridgeStub.c" -o "$tmp/native-stub.o"
swiftc -warnings-as-errors -swift-version 6 -I "$module/include" "$module/apple/SpyderNativeHost.swift" "$module/tests/apple/NativeHostBridgeTests.swift" "$tmp/native-stub.o" -o "$tmp/native-bridge"
"$tmp/native-bridge"
swiftc -warnings-as-errors -swift-version 5 -typecheck "${provider[@]}"
# Compile the real local credential boundary as well as the command bridge.
swiftc -warnings-as-errors -swift-version 6 -I "$module/include" -typecheck "$module/apple/SpyderMessengerKeyMaterial.swift" "$module/tests/apple/KeyLifecycleTests.swift"
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 -I "$module/include" -typecheck "${provider[@]}" "$module/apple/SpyderNativeHost.swift" "$module/apple/SpyderWalletNativeChannel.swift" "$module/apple/SpyderMessengerKeyMaterial.swift" "$module/apple/SpyderMessengerKeychain.swift"
swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 -D SPYDER_MESSENGER_CALLS -typecheck "${provider[@]}" "$module/apple/SpyderForegroundCalls.swift"
swiftc -warnings-as-errors -swift-version 6 modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift modules/spyder-light-node/tests/apple/CheckpointPolicyTests.swift -o "$tmp/checkpoint"
"$tmp/checkpoint"
swiftc -warnings-as-errors -swift-version 6 Packages/SpyderCore/Sources/SpyderCore/IdentityNetworkOperation.swift "$module/tests/apple/IdentityNetworkOperationTests.swift" -o "$tmp/account-operation"
"$tmp/account-operation"
for version in 5 6; do
  swiftc -warnings-as-errors -swift-version "$version" Console/Security/WalletSessionPolicy.swift Console/ChatLive/SpyderMessengerSessionPolicy.swift ci/tests/spyder_messenger_session_driver.swift -o "$tmp/session-policy"
  "$tmp/session-policy"
done
# Actual Apple SDK typecheck/link is performed by xcodebuild in the workflow.
find Console Shared/SpyderID "$module/apple" -name '*.swift' -print0 | xargs -0 swiftc -parse -D SPYDER_MESSENGER_V2
echo 'PASS current native Messenger source checks (not live network or release approval)'
