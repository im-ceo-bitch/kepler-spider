# CI recovery

Previous transport-only archive had a single modules/ top-level directory. The existing unpacker strips it as a wrapper. This archive deliberately contains both modules/ and docs/. It overlays all three previous hotfixes at their correct paths. The validation script verifies actual file SHA-256 hashes before Cargo and gathers failures for separate feature sets. Release approval remains blocked. No wallet, blockchain, or workflow changes. Stray files from prior extraction are not removed automatically.
