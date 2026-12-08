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
errors = []
for name, expected in manifest.items():
    path = Path(name)
    actual = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else 'MISSING'
    if actual != expected:
        errors.append(name + ' expected=' + expected + ' actual=' + actual)
    else:
        print('Verified source:', name, actual)
if errors:
    raise SystemExit('PATCH NOT APPLIED TO EXPECTED PATHS:\n' + '\n'.join(errors))
PYVERIFY
python3 ci/verify_messenger_block09.py
node --test server/test/*.mjs tests/*.test.mjs MessageChain/tests/*.test.mjs docs/messenger/block01/legacy-characterization.test.mjs
command -v swiftc >/dev/null || { echo 'BLOCKED: swiftc unavailable' >&2; exit 2; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
verify_swift_variant() {
  swiftc "$@" Console/ChatLive/SpyderMessengerCutoverPolicy.swift modules/spyder-communication/tests/apple/CutoverPolicyTests.swift -o "$tmp/cutover"
  "$tmp/cutover"
  swiftc -parse "$@" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderChatService.swift Console/ConsoleApp.swift Console/Features/Chats/{ChatDetailView,ChatsHomeView,SpyderConversationModels,SpyderInvitePage}.swift
}
verify_swift_variant
verify_swift_variant -D SPYDER_MESSENGER_V2
swiftc modules/spyder-communication/apple/SpyderCallPolicy.swift modules/spyder-communication/tests/apple/CallPolicyTests.swift -o "$tmp/calls"
"$tmp/calls"
swiftc modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift modules/spyder-light-node/tests/apple/CheckpointPolicyTests.swift -o "$tmp/checkpoint"
"$tmp/checkpoint"
swiftc -parse modules/spyder-light-node/apple/SpyderCheckpointKeychain.swift modules/spyder-communication/apple/SpyderCallKitAdapter.swift modules/spyder-communication/apple/SpyderWebRTCAdapter.swift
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
if [[ "$failed" != 0 ]]; then
  echo 'FAIL: one or more candidate checks failed; see all groups above.' >&2
  exit 1
fi
if [[ "$mode" == rust ]]; then echo 'PASS candidate Rust test run only; NOT a release approval'; exit 0; fi
# This revision is intentionally non-releasable. A future implementation must
# replace this hard stop with a checked acceptance process tied to the exact build.
python3 ci/messenger_release_status.py
