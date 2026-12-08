#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/verify_mailbox_sql.py
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable; new Rust and daemon not compiled'; exit 2; }
args=(); if [[ -f Cargo.lock ]]; then args+=(--locked); fi
cargo test "${args[@]}" --no-default-features
cargo test "${args[@]}"
cargo build "${args[@]}" --bin spyder-mailbox
