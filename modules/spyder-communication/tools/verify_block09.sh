#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
python3 ci/verify_messenger_block09.py
node --test server/test/*.mjs tests/*.test.mjs MessageChain/tests/*.test.mjs docs/messenger/block01/legacy-characterization.test.mjs
command -v swiftc >/dev/null || { echo 'BLOCKED: swiftc missing'; exit 2; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
for mode in legacy candidate; do
  flags=(); if [[ "$mode" == candidate ]]; then flags+=(-D SPYDER_MESSENGER_V2); fi
  swiftc "${flags[@]}" Console/ChatLive/SpyderMessengerCutoverPolicy.swift modules/spyder-communication/tests/apple/CutoverPolicyTests.swift -o "$tmp/test"
  "$tmp/test"
  swiftc -parse "${flags[@]}" Console/ChatLive/SpyderMessengerCandidateBackend.swift Console/ChatLive/SpyderChatService.swift Console/ConsoleApp.swift Console/Features/Chats/{ChatDetailView,ChatsHomeView,SpyderConversationModels,SpyderInvitePage}.swift
done
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable; runtime not compiled'; exit 2; }
cd modules/spyder-communication
flags=(); if [[ -f Cargo.lock ]]; then flags+=(--locked); fi
cargo test "${flags[@]}" --no-default-features
cargo test "${flags[@]}"
echo 'Source checks only; NOT a production release gate. Real backend registration, Apple SDK build, and device integration tests remain required.'
