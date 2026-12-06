#!/usr/bin/env bash
# Run on macOS with Rust stable, Xcode and XcodeGen. Deliberately opt-in, no CI edits.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'macOS/Xcode required' >&2; exit 1; }
command -v cargo >/dev/null; command -v rustup >/dev/null; command -v xcodegen >/dev/null
[[ -f Cargo.lock ]] || { echo 'Generate and review Cargo.lock first: cd modules/spy && cargo generate-lockfile' >&2; exit 1; }
cargo test --workspace --locked
# Do not silently downgrade if any architecture fails.
targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-ios-macabi x86_64-apple-ios-macabi)
for t in "${targets[@]}"; do rustup target add "$t"; done
for t in "${targets[@]}"; do
  SDKROOT=$(xcrun --sdk "$([[ "$t" == *macabi ]] && echo macosx || { [[ "$t" == *-sim || "$t" == x86_64-apple-ios ]] && echo iphonesimulator || echo iphoneos; })" --show-sdk-path) cargo build --release --target "$t" -p spy-core --locked
done
mkdir -p build/headers
cp bindings/c-api/spy_core.h bindings/c-api/module.modulemap build/headers/
xcrun lipo -create target/aarch64-apple-ios-sim/release/libspy_core.a target/x86_64-apple-ios/release/libspy_core.a -output build/libspy_sim.a
xcrun lipo -create target/aarch64-apple-ios-macabi/release/libspy_core.a target/x86_64-apple-ios-macabi/release/libspy_core.a -output build/libspy_macabi.a
rm -rf build/SpyCoreFFI.xcframework
xcodebuild -create-xcframework \
  -library target/aarch64-apple-ios/release/libspy_core.a -headers build/headers \
  -library build/libspy_sim.a -headers build/headers \
  -library build/libspy_macabi.a -headers build/headers \
  -output build/SpyCoreFFI.xcframework
python3 tools/prepare_project.py
