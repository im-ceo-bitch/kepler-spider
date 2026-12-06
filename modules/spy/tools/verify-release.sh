#!/usr/bin/env bash
# Experimental local build gate. Does not upload, sign, modify stable CI or certify production safety.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'macOS with Xcode required' >&2; exit 1; }
command -v cargo >/dev/null; command -v xcodegen >/dev/null; command -v xcodebuild >/dev/null
[[ -f Cargo.lock ]] || { echo 'Generate, review, commit Cargo.lock before running this gate' >&2; exit 1; }
cargo audit --version >/dev/null || { echo 'Install and review cargo-audit before release verification' >&2; exit 1; }
bash tools/test-local.sh
cargo audit
bash tools/prepare-ios.sh
cd ../..
xcodegen generate --spec project.spy.generated.yml
xcodebuild -project Console.xcodeproj -scheme Console -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath modules/spy/build/DerivedData CODE_SIGNING_ALLOWED=NO build-for-testing
xcodebuild -project Console.xcodeproj -scheme Console -configuration Debug -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath modules/spy/build/DerivedData-Catalyst CODE_SIGNING_ALLOWED=NO build
printf '\nCompile gates passed. Still require signed-device tests, runtime memory checks, independent audit and explicit release approval.\n'
