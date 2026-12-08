# Candidate dependency lock

The Cargo.lock is the exact file from GitHub Actions run 47998327635, artifact 16139568439. Its containing ZIP SHA-256 matches the digest in the supplied CI logs. All eight Rust candidate configurations passed in that run using --locked.

- Artifact ZIP SHA-256: `a0b245f49373f42fd0c7fa57049c42323ab162884a6a05150070c3d9bebc82cc`
- Cargo.lock SHA-256: `5301ec3a42cbdea287d60320d0f642d9fe79eed4daa826902aec3d8924fa5c4b`
- Lockfile format: 4
- Package entries: 503
- Rust/Cargo: 1.100.1 (CI environment)

The existing validation script now verifies the lockfile through ci-recovery-sha256.json before running tests. Keep it committed; do not regenerate as a routine build step. This is not a security audit, production approval, or activation of the new backend. No runtime source, workflows, or release gates are changed.
