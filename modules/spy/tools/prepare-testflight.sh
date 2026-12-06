#!/usr/bin/env bash
# Experimental iOS device build only. No signing or uploading here.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'macOS/Xcode required' >&2; exit 1; }
command -v rustup >/dev/null; command -v xcodebuild >/dev/null
rustup toolchain install stable --profile minimal
rustup target add --toolchain stable aarch64-apple-ios
rustc +stable --version
cargo +stable --version
if [[ ! -f Cargo.lock ]]; then
  [[ ${SPY_ALLOW_EXPERIMENTAL_LOCK_GENERATION:-0} == 1 ]] || { echo 'Reviewed Cargo.lock required' >&2; exit 1; }
  cargo +stable generate-lockfile
  echo '::warning::Experimental lockfile generated on this run; review the CI artifact before production release.'
fi
cargo +stable test --workspace --locked -- --test-threads=1
export SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo +stable build --release --target aarch64-apple-ios -p spy-core --locked
mkdir -p build/headers
cp bindings/c-api/spy_core.h bindings/c-api/module.modulemap build/headers/
rm -rf build/SpyCoreFFI.xcframework
xcodebuild -create-xcframework -library target/aarch64-apple-ios/release/libspy_core.a -headers build/headers -output build/SpyCoreFFI.xcframework
xcrun lipo -verify_arch arm64 target/aarch64-apple-ios/release/libspy_core.a
python3 tools/prepare_project.py
