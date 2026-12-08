#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable; Block 05 Rust tests not run'; exit 2; }
args=(); if [[ -f Cargo.lock ]]; then args+=(--locked); fi
cargo test "${args[@]}" --no-default-features
cargo test "${args[@]}" --test binding instant_messaging:: -- --nocapture
cargo test "${args[@]}"
# Do not confuse fixture tests with verified production Signal integration.
echo 'Journal/transport test gate only; persistent upstream Signal adapter and end-to-end release gates remain.'
