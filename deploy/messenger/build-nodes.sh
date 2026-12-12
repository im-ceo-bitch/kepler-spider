#!/usr/bin/env bash
# Build the existing Rust binaries only. No automatic deployment or secrets.
set -euo pipefail
cd "$(dirname "$0")/../.."
command -v cargo >/dev/null || { echo 'Cargo unavailable' >&2; exit 2; }
manifest=modules/spyder-communication/Cargo.toml
cargo build --locked --release --manifest-path "$manifest" --bin spyder-relay --bin spyder-mailbox --bin spyder-push
