#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v swiftc >/dev/null; then
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  swiftc apple/SpyderCallPolicy.swift tests/apple/CallPolicyTests.swift -o "$tmp/policy"
  "$tmp/policy"
  swiftc -parse apple/SpyderWebRTCAdapter.swift apple/SpyderCallKitAdapter.swift
else
  echo 'BLOCKED: Swift compiler missing'; exit 2
fi
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable; Rust calls and integration not compiled'; exit 2; }
args=(); if [[ -f Cargo.lock ]]; then args+=(--locked); fi
cargo test "${args[@]}" --no-default-features
cargo test "${args[@]}"
# Native iOS WebRTC/CallKit build and physical call tests are separate gates.
