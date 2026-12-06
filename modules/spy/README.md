# SPY — independent SDK, cumulative blocks 01–04 (experimental 0.3)

`modules/spy/` is portable: Rust core contains no Wallet/iOS, filesystem, network or chain dependency. The password wire profile is unchanged from Foundation. Identity mode is a separate experimental HPKE profile, one verified public key per file, not sender authentication. `specification/SPY-1.0.md` defines exact bytes. No public release or registration yet.

## Contents
- `spy-core/`: Rust Argon2id/XChaCha20-Poly1305 and HPKE source, strict bounds, borrowed inner parser, zeroizing owned buffers, C ABI; password fixture, tamper, wrong-key and FFI tests. **Not compiled in the delivery environment.**
- `bindings/c-api/`: portable ABI header and Clang module map. Android can use this through a future JNI adapter; Kotlin bindings are not implemented.
- `bindings/swift/`: reusable Swift payload adapter and serialized Rust bridge. No independent Swift cryptography.
- `reference/`: tested Python password reference, not production.
- `tools/`: local tests and opt-in macOS build script. `Console/Features/SPY` is a separate iOS UI adapter in the host repo, not part of Rust SDK.

## Verify
Requires Python 3.10+, libsodium, argon2-cffi, Swift and clang for the local checks:
```sh
cd modules/spy
python3 -m pip install -r reference/requirements.txt
bash tools/test-local.sh
cargo test --workspace
```
Last command requires Rust stable and crates.io access; not run for this archive. Direct crypto crate versions are pinned; Cargo.lock has not been generated. Before release, generate and commit Cargo.lock on a Rust-capable machine, verify transitive dependencies, advisory scan, licenses, and Rust interoperability against the independent HPKE fixture. No production reliance until audit and platform validation.

## Wallet opt-in integration (not the normal TestFlight workflow)
From repo root on macOS with Xcode, XcodeGen, stable rustup/cargo and network access:
```sh
(cd modules/spy && cargo generate-lockfile) # review and commit lockfile before build
bash modules/spy/tools/prepare-ios.sh
xcodegen generate --spec project.spy.generated.yml
```
The script stops on any failed Rust test or architecture build; generates an XCFramework for device, simulator (arm64 and x86_64), Catalyst (arm64 and x86_64), then an experimental project spec and Info.plist. Open the generated Console.xcodeproj and use a debug simulator/device build. XcodeGen integration/linking, signing, real device, external Files/Telegram opening, and Catalyst remain unverified. Do not upload this as a production TestFlight release. The normal `project.yml`, original plist and workflows are untouched; generating normal spec restores original build path. Generated files and build products are intentionally not shipped.

Experimental Wallet screen: Spider Pass → SPY files, select files → generate or enter password (16+ UTF-8 bytes on creation) → Create → Save encrypted file in Files → share `.spy` from Files to Telegram. On recipient device with experimental app installed, open `.spy` through system Open In (password reader can open from app entry without creating Wallet account; confirm on device). Enter password separately via trusted channel. Reader lists authenticated attachments and previews UTF-8 plain text up to 64 KiB on explicit request only. No external preview, auto-extraction, plaintext temp file, or embedded-code execution. File importer also accepts `.data` so renamed files can be manually selected; header rather than extension determines validity. Background/navigation clears screen state; an in-flight native operation may finish but its result is discarded. Swift/OS copies cannot be guaranteed zeroized.

**Not yet implemented:** Automatic Spyder ID key directory/pairing, document signatures, document/image/PDF/media viewer, direct share sheet, persistent Vault indexing, Spyder Storage, standalone reader, Android JNI, large-file streaming, security audit, public registration. The file engine never receives financial signing keys or mnemonic; the optional Wallet identity adapter uses the existing authenticated mnemonic to derive a separate SPY recipient key. HPKE Base mode does not authenticate a sender; weak passwords may be guessed offline. Header, external filename, size and transport metadata remain observable. No remote revocation of already disclosed plaintext. 64 MiB encoded limit. No real confidential data until audit.

## Block 04 / 0.3 update (supersedes old 0.2 limitations where stated)

See `BLOCK_04_STATUS_RU.md`. The identity UI adapter now exists as opt-in source, with signed public recipient cards; not a verified release. Recipient gets their public card via Vault → SPY → Create → Spyder ID → My public recipient card; sends the public card and independently confirms the complete Spyder ID. Sender enters the card and independently verified ID, saves encrypted `.spy`, shares via Files/Telegram. Recipient opens in the experimental Wallet, selects Spyder ID and authenticates against the existing bound identity. Password mode remains usable without an account. No password is exchanged in identity mode. No automatic directory or sender authentication. The `spy-file-recipient-x25519.v1` derivation and card format are documented in the specification. Both recipient binding and cryptography still require native validation. Do not use real secrets.

On a Mac with Rust/Xcode/XcodeGen and libsodium, install the test requirements, run `cargo generate-lockfile` inside `modules/spy`, review and commit the resulting lockfile. `bash modules/spy/tools/verify-release.sh` (from repo root) runs the checks, cargo audit, Rust test/builds and unsigned simulator/Catalyst compilation. It does not sign or upload. On Mac, the Swift local test also checks the public card fixture through CryptoKit; this check is not available on Linux. Restore normal project via `xcodegen generate --spec project.yml`. Generated experimental spec/plist are not packaged. No external registration has been done.
