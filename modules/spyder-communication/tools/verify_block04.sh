#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable'; exit 2; }
# First build resolves dependencies; commit Cargo.lock after review. For repeat
# runs use the lockfile, and review all dependency changes before distribution.
args=(); if [[ -f Cargo.lock ]]; then args+=(--locked); fi
cargo test "${args[@]}" --no-default-features
cargo test "${args[@]}"
# Explicit opt-in: official libsignal is AGPL-3.0; lab only, not distributed.
if [[ ${SPYDER_ENABLE_SIGNAL_LAB:-0} == 1 ]]; then
  cargo test "${args[@]}" --features signal-lab
else
  echo 'SKIPPED: Signal lab (set SPYDER_ENABLE_SIGNAL_LAB=1 to run)'
fi
