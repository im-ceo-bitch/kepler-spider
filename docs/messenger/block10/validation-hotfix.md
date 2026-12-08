# Messenger validation hotfix

Fixes the macOS Bash nounset failure in verify_block10.sh by replacing empty
array expansions with function positional parameters and explicit Cargo flags.
Candidate mode generates a Cargo.lock when absent, then uses --locked for all
communication crate checks. Release mode still rejects a missing lock and the
production approval gate is unchanged.

Local Linux checks: 73 Node tests, 50 Swift cutover checks, 10 call policy
checks and 14 checkpoint policy checks passed. Rust compilation and macOS
execution have not been verified by this hotfix.
