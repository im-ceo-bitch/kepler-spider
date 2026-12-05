#!/usr/bin/env bash
# Non-deploying release verification. No credentials, publishing or signing.
set -u
cd "$(dirname "$0")/.." || exit 1
status=0
run() { printf '\n== %s ==\n' "$1"; shift; "$@" || { local rc=$?; printf 'FAILED (%s)\n' "$rc" >&2; status=1; }; }
case "${1:-local}" in
  local)
    run 'Repository integrity' python3 ci/verify_repo.py
    # These directories have conflicting Python module names. Keep separate processes.
    run 'CI regression suite' python3 -m pytest ci/tests -q --tb=line
    run 'Root regression suite' python3 -m pytest tests -q --tb=line
    run 'Server tests' bash -c 'cd server && npm run check'
    run 'MessageChain and relay tests' node --test MessageChain/tests/*.mjs tests/*.mjs
    if command -v swiftc >/dev/null 2>&1; then
      # File paths in these source directories contain no whitespace in this release.
      run 'Swift parser (not type checking)' bash -c 'find Console Shared Tests -name "*.swift" -print0 | xargs -0 swiftc -frontend -parse'
    else
      echo 'Swift compiler missing: parser checks not executed.' >&2; status=1
    fi
    ;;
  apple)
    for tool in xcodegen xcodebuild; do
      command -v "$tool" >/dev/null 2>&1 || { echo "$tool is required on macOS." >&2; exit 1; }
    done
    run 'Xcode version' xcodebuild -version
    run 'Generate project' xcodegen generate --spec project.yml
    if [ "$status" -ne 0 ]; then exit "$status"; fi
    derived="$(mktemp -d "${TMPDIR:-/tmp}/spyder-native-qa.XXXXXX")" || exit 1
    trap 'rm -rf -- "$derived"' EXIT
    # Match the host-only device Release configuration from TestFlight. A clean
    # DerivedData build prevents a syntax-only check from being mistaken for
    # a successful compile. Signed archive and physical Face ID are separate.
    run 'Unsigned device compilation (not TestFlight)' xcodebuild \
      -project Console.xcodeproj -scheme Console -configuration Release \
      -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
      SUPPORTS_MACCATALYST=NO COMPILER_INDEX_STORE_ENABLE=NO \
      COMPILATION_CACHE_ENABLE_CACHING=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
    if [ -n "${SPYDER_SIMULATOR_DESTINATION:-}" ]; then
      run 'Simulator unit tests' xcodebuild -project Console.xcodeproj -scheme Console -configuration Debug -destination "$SPYDER_SIMULATOR_DESTINATION" -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO test
    else
      echo 'Simulator tests NOT RUN. Set SPYDER_SIMULATOR_DESTINATION to a valid destination.'
    fi
    ;;
  *) echo 'Usage: bash ci/verify_native_experience_release.sh [local|apple]' >&2; exit 2 ;;
esac
exit "$status"
