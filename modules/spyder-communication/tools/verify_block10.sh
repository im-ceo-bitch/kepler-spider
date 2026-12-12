#!/usr/bin/env bash
# Current cumulative Production Experience 01–08 candidate; never approves release.
# The historical verifier and all historical hash ledgers remain archived unchanged.
set -euo pipefail
cd "$(dirname "$0")/../../.."
mode="${1:-local}"
case "$mode" in local|rust|release) ;; *) echo 'Usage: verify_block10.sh [local|rust|release]' >&2; exit 64;; esac
python3 ci/verify_production_snapshot.py
# On the existing macOS Candidate Validation workflow libsodium is not installed
# explicitly. Install only on that runner, never silently modify a developer host.
if [[ "$(uname -s)" == Darwin && "${GITHUB_ACTIONS:-}" == true ]]; then
  brew list --versions libsodium >/dev/null 2>&1 || HOMEBREW_NO_AUTO_UPDATE=1 brew install libsodium
fi
bash ci/verify_messenger_testflight.sh local
python3 -m unittest discover -s ci/tests -v
node --test MessageChain/tests/*.test.mjs
if [[ "$mode" == local ]]; then
  echo 'PASS current source candidate checks only; no Rust/Apple SDK or production approval'
  exit 0
fi
command -v cargo >/dev/null || { echo 'BLOCKED: Cargo unavailable' >&2; exit 2; }
export CARGO_TERM_COLOR=never
failed=0
run_check() {
  local label="$1"; shift
  echo "::group::$label"
  if "$@"; then echo "PASS: $label"; else local rc=$?; echo "::error::FAIL: $label (exit $rc)"; failed=1; fi
  echo '::endgroup::'
}
manifest=modules/spyder-communication/Cargo.toml
run_check 'Light Node chain' cargo test --manifest-path modules/spyder-light-node/chain/Cargo.toml --locked --all-targets
run_check 'Light Node FFI' cargo test --manifest-path modules/spyder-light-node/ffi/Cargo.toml --locked --all-targets
run_check 'Communication core' cargo test --manifest-path "$manifest" --locked --no-default-features --all-targets
run_check 'Communication transport' cargo test --manifest-path "$manifest" --locked --all-targets
run_check 'Signal laboratory' cargo test --manifest-path "$manifest" --locked --no-default-features --features signal-lab --all-targets
run_check 'MLS laboratory' cargo test --manifest-path "$manifest" --locked --no-default-features --features mls-lab --all-targets
run_check 'Communication all features' cargo test --manifest-path "$manifest" --locked --all-features --all-targets
run_check 'Communication all features build' cargo build --manifest-path "$manifest" --locked --all-features --all-targets
# Preserve actual production feature and FFI combinations as an explicit check.
run_check 'TestFlight Rust feature matrix' bash ci/verify_messenger_testflight.sh rust
if [[ "$failed" == 0 && "${GITHUB_ACTIONS:-}" == true && "$(uname -s)" == Darwin ]]; then
  if ! command -v xcodegen >/dev/null; then run_check 'Install XcodeGen' env HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen; fi
  if [[ "$failed" == 0 ]]; then run_check 'Apple device candidate compile/link' python3 modules/spyder-communication/tools/build_apple_candidate.py --platform device; fi
fi
if [[ "$failed" != 0 ]]; then echo 'FAIL: candidate tests failed' >&2; exit 1; fi
if [[ "$mode" == rust ]]; then echo 'PASS candidate verification; NOT a release approval'; exit 0; fi
python3 ci/messenger_release_status.py
