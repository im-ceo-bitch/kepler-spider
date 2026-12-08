#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/verify_media_vector.py
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable; Rust/MLS/media/device-sync not compiled'; exit 2; }
args=(); if [[ -f Cargo.lock ]]; then args+=(--locked); fi
cargo test "${args[@]}" --no-default-features
cargo test "${args[@]}"
cargo test "${args[@]}" --features mls-lab
