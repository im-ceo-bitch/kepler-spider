#!/usr/bin/env bash
# Independent verification of current Messenger target, not historical wallet manifests.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-local}
module=modules/spyder-communication
chain=modules/spyder-light-node/chain
if [[ "$mode" == rust ]]; then
  cargo check --manifest-path "$chain/Cargo.toml" --locked --no-default-features --lib
  cargo test --manifest-path modules/spyder-light-node/ffi/Cargo.toml --locked --lib
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab --lib
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab,server-fixtures --test binding
  cargo test --manifest-path "$module/Cargo.toml" --locked --no-default-features --features transport,signal-lab --tests
  exit 0
fi
[[ "$mode" == local ]] || { echo 'Usage: verify_messenger_testflight.sh [local|rust]'; exit 64; }
python3 ci/verify_repo.py
python3 "$module/tools/test_apple_candidate.py"
python3 "$module/tools/test_mailbox_plan.py"
python3 "$module/tools/test_push_sql.py"
python3 "$module/tools/test_production_security.py"
if [[ "$(uname -s)" == Darwin ]]; then
  export SPYDER_SODIUM_LIBRARY="$(brew --prefix libsodium)/lib/libsodium.dylib"
fi
python3 "$module/tools/verify_media_vector.py"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
swiftc -D SPYDER_MESSENGER_V2 Console/ChatLive/SpyderMessengerCutoverPolicy.swift "$module/tests/apple/CutoverPolicyTests.swift" -o "$tmp/cutover"
"$tmp/cutover"
swiftc -warnings-as-errors -swift-version 6 modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift "$module/apple/SpyderMessengerNetworkConfig.swift" "$module/tests/apple/NetworkConfigTests.swift" -o "$tmp/network-config"
"$tmp/network-config"
swiftc -warnings-as-errors -swift-version 6 Console/ChatLive/SpyderIdentityProofSync.swift Packages/SpyderCore/Sources/SpyderCore/CommunicationDeviceBinding.swift "$module/tests/apple/IdentityProvisioningTests.swift" -o "$tmp/identity"
"$tmp/identity" "$module/test-vectors/binding-v1.json"
python3 "$module/tools/verify_wallet_provider.py" "$tmp/wallet-models.swift"
provider=("$tmp/wallet-models.swift" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderMessengerCutoverPolicy.swift Console/ChatLive/SpyderNativeWalletBackend.swift Console/ChatLive/SpyderIdentityProofSync.swift Console/ChatLive/SpyderPeerDirectory.swift)
for suite in NativeWalletBackendTests ProvisioningLifecycleTests PeerDirectoryTests; do
  swiftc -warnings-as-errors -swift-version 6 -D SPYDER_MESSENGER_V2 "${provider[@]}" "$module/tests/apple/$suite.swift" -o "$tmp/$suite"
  "$tmp/$suite"
done
# Actual Apple SDK typecheck/link is performed by xcodebuild in the workflow.
find Console Shared/SpyderID "$module/apple" -name '*.swift' -print0 | xargs -0 swiftc -parse -D SPYDER_MESSENGER_V2
echo 'PASS current native Messenger source checks (not live network or release approval)'
