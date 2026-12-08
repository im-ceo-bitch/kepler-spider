#!/usr/bin/env bash
# This script verifies a candidate; it never enables the new backend or uploads anything.
set -euo pipefail
cd "$(dirname "$0")/../../.."
mode="${1:-local}"
case "$mode" in local|rust|release) ;; *) echo 'Usage: verify_block10.sh [local|rust|release]' >&2; exit 64;; esac
python3 ci/verify_messenger_block09.py
node --test server/test/*.mjs tests/*.test.mjs MessageChain/tests/*.test.mjs docs/messenger/block01/legacy-characterization.test.mjs
command -v swiftc >/dev/null || { echo 'BLOCKED: swiftc unavailable' >&2; exit 2; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for variant in legacy candidate; do
  flags=(); if [[ "$variant" == candidate ]]; then flags+=(-D SPYDER_MESSENGER_V2); fi
  swiftc "${flags[@]}" Console/ChatLive/SpyderMessengerCutoverPolicy.swift modules/spyder-communication/tests/apple/CutoverPolicyTests.swift -o "$tmp/cutover"
  "$tmp/cutover"
  swiftc -parse "${flags[@]}" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderChatService.swift Console/ConsoleApp.swift Console/Features/Chats/{ChatDetailView,ChatsHomeView,SpyderConversationModels,SpyderInvitePage}.swift
done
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
# Test both vendored blockchain and FFI with their checked-in locks.
(cd modules/spyder-light-node/chain && cargo test --locked --all-targets)
(cd modules/spyder-light-node/ffi && cargo test --locked --all-targets)
(
  cd modules/spyder-communication
  # Candidate has no reviewed lock yet. Only the research mode can resolve one.
  args=()
  if [[ -f Cargo.lock ]]; then args+=(--locked); elif [[ "$mode" == release ]]; then echo 'BLOCKED: no reviewed communication Cargo.lock' >&2; exit 2; else echo 'RESEARCH: resolving dependencies; review and commit Cargo.lock before release'; fi
  cargo test "${args[@]}" --no-default-features --all-targets
  cargo test "${args[@]}" --all-targets
  cargo test "${args[@]}" --all-features --all-targets
  cargo build "${args[@]}" --all-features --all-targets
)
if [[ "$mode" == rust ]]; then echo 'PASS candidate Rust test run only; NOT a release approval'; exit 0; fi
# This revision is intentionally non-releasable. A future implementation must
# replace this hard stop with a checked acceptance process tied to the exact build.
python3 ci/messenger_release_status.py
