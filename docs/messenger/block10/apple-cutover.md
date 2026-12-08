# Apple candidate cutover (compile/link gate, not production activation)

This stage adds an isolated, unsigned Xcode project generated from the current
`project.yml`, with explicit production adapter sources, the real Rust static
library, and both candidate compile flags. The base project, existing TestFlight
workflow and financial logic are not changed. No legacy fallback is permitted
in the candidate. The real Wallet still uses its existing backend unless a
separate candidate is built and a verified startup configuration is supplied.

## On a Mac with Xcode, Rust, XcodeGen, protoc, CMake, Ninja and Ruby

From the repository root:

```
python3 modules/spyder-communication/tools/build_apple_candidate.py --plan
python3 modules/spyder-communication/tools/build_apple_candidate.py --platform device
python3 modules/spyder-communication/tools/build_apple_candidate.py --platform all
```

The device-only option reduces first verification work. `all` builds five Rust
architectures: ARM64 iOS, ARM64/x86_64 iOS simulator and ARM64/x86_64 Mac Catalyst.
Mac Catalyst uses the macOS SDK and the iOS deployment target. All Rust builds use
`--locked --release --lib --all-features`. Dependencies are not upgraded. The script
reads required native linker flags from rustc, checks C symbols and architecture
slices, makes a static XCFramework, generates a separate Xcode project and builds
it unsigned for the requested platforms. Intermediate files and native build
logs remain in `.build/messenger-apple-*`. No test stub is linked. It does not
create an archive or upload to TestFlight. A successful compile/link is not
network integration, UI acceptance, or release approval. External WebRTC has not
been supplied or pinned, so the conditional WebRTC adapter is not compiled by this
script; the call-control code is checked but the native media path remains blocked.

`SpyderWalletIdentityBootstrap.startAndRegister` is the explicit entry point for a
trusted caller. It only installs a verified backend in the candidate after a
fresh ownership/lock check. Registry startup tickets invalidate in-flight work
on lock, profile switch or cancellation. Duplicate startup and late completion
cannot replace an active provider. Unit tests use a fake backend only. Actual
startup is not automatically wired into the application: real chain anchors,
registered device/name, trusted endpoints, directory and mailbox publication,
rollback-safe checkpoint callback and refresh orchestration are still needed.
Do not set the candidate flags in the shipping `project.yml`.

## Local verification

`verify_block10.sh local` now also runs the provisioning lifecycle tests and
spec/metadata tests. These exercise candidate generation and failure cases; they
cannot substitute for Rust compilation, Xcode, WebRTC or device testing.

## Remaining gates

- Run locked Rust and Apple compile/link on the exact cumulative revision.
- Real chain enrollment, trust pins and public directory/relay provisioning;
  durable checkpoint adapter wiring and recurring proof/key refresh.
- Media, MLS, history sync and offline first contact; WebRTC XCFramework,
  CallKit integration, renderer, TURN, PushKit/APNs; actual device testing.
- Migration, production activation, licensing and independent security audit.

The release approval script intentionally remains blocked. Do not promote this
source candidate or delete the legacy engine before those gates pass.
