# Signal compilation hotfix

CI run 47996340614: core, transport, MLS, Light Node and FFI tests passed. Signal-only and combined configurations failed with E0631 at the two calculate_signature calls in signal_lab.rs. The library returns CurveError instead of SignalProtocolError. The generic redacting error mapper handles both without changing cryptographic operations, dependencies or release gating.

This overlay includes the prior CI recovery patch and extends its pre-build SHA-256 verification to signal_lab.rs. The existing combined-feature test includes PQXDH/Ratchet roundtrip and replay/tamper rejection. Rust compilation must be verified by CI; this overlay is not a release approval.
