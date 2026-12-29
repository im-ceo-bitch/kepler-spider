#!/usr/bin/env bash
# Build from a reviewed checkout. No fixture generator, Signal lab or uploads.
set -euo pipefail
cd "$(dirname "$0")/../.."
cargo build --locked --release --manifest-path modules/spyder-communication/Cargo.toml \
  --no-default-features --features transport,pilot-validator \
  --bin spider-validator --bin spyder-relay --bin spyder-mailbox --bin spyder-push \
  --bin spyder-probe --bin spyder-directory
