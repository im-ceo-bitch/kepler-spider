# Messenger dependency hotfix 02 — OpenMLS

GitHub Actions run 129745620152 passed the existing Swift checks and 83 Rust tests in the chain and FFI crates. Communication lockfile generation then failed because openmls_rust_crypto 0.4.1 resolves hpke-rs 0.3.0, hpke-rs-libcrux 0.3.0, libcrux-kem 0.0.3 and yanked libcrux-ml-kem =0.0.3.

Pin OpenMLS 0.9.2, RustCrypto provider 0.6.0 and basic credential 0.6.0. The provider uses the hpke-rs 0.7 family and the three packages use openmls_traits 0.6. The selected OpenMLS release includes the October 22, 2026 fixes. Existing MLS feature and tests remain enabled; no fallback or yanked crate override.

Upstream references:
- https://docs.rs/crate/openmls/0.9.2
- https://docs.rs/crate/openmls_rust_crypto/0.6.0
- https://docs.rs/crate/openmls_basic_credential/0.6.0
- https://github.com/openmls/openmls/security/advisories/GHSA-94v4-rg25-x625

Apply on top of the cumulative Wallet candidate and previous CI hotfix. Re-run Candidate validation. Preserve its resolved Cargo.lock artifact for review. This is a manifest-level fix, not a validated Cargo resolution or successful Rust build. No Cargo executable is available in the authoring environment. No release gate or existing Wallet code changed.
