# SPY 1.0 — draft 0.3

Status: experimental wire format, not a registered standard or production security release. File extension `.spy`. No network, account, chain, or wallet dependency. Password reference profile tested; identity profile draft implemented in Rust source, checked against an independent Python HPKE oracle and RFC 9180 vector; Rust build interoperability remains unverified. All integers unsigned big-endian. Byte ranges below are zero-based, end-exclusive.

## Outer envelope

| Offset | Size | Field |
|---|---:|---|
| 0 | 8 | magic `53 50 59 00 0d 0a 1a 0a` |
| 8 | 2 | version = 1 |
| 10 | 1 | profile = 1 (password), 2 (identity draft; see separate header below) |
| 11 | 1 | suite = 1 |
| 12 | 8 | ciphertext length, including 16-byte tag |
| 20 | 24 | payload nonce |
| 44 | 16 | password salt |
| 60 | 24 | key-wrap nonce |
| 84 | 48 | wrapped 32-byte content encryption key (CEK), including tag |
| 132 | variable | encrypted payload |

Password profile: derive 32-byte KEK using Argon2id v19, m=65536 KiB, t=3, p=4, 16-byte salt. Password is exact UTF-8 (no trim, normalization, case folding or NUL termination), 1–1024 bytes. Writers SHOULD use generated high-entropy passwords (at least 128 bits of randomness); do not claim weak passwords are safe. Fresh CEK (32 bytes), salt, and both nonces from OS CSPRNG for each creation. XChaCha20-Poly1305 IETF combined ciphertext/tag, key 32, nonce 24, tag 16. Wrap CEK using KEK, wrap nonce, AAD `SPY1/key-wrap\x00` (ASCII plus NUL) concatenated with bytes [0:84]. Encrypt payload using CEK, payload nonce, AAD `SPY1/payload\x00` plus bytes [0:132]. Header is authenticated but not encrypted. No key, password, inner metadata or thumbnail is plaintext. External filename, size, profile, and version remain visible. An authenticated file does not by itself establish the author's identity.

## Inner payload (encrypted in full)

`u16 entry_count` (1–128), followed by each entry: `u16 name_length`, `u16 media_type_length`, `u64 content_length`, then name UTF-8 bytes, media type ASCII bytes, content bytes. Name length 1–255 bytes; single filename only, not `.` or `..`, no `/`, `\\`, `:`, NUL or Unicode category Cc; names unique by exact UTF-8 bytes. Media type 3–127 ASCII bytes, lowercase type/subtype, each component consists of `[a-z0-9!#$&^_.+-]`, exactly one slash, nonempty parts. Treat as an untrusted display hint, never execute embedded content. No compression or external references. No trailing data. Maximum total encoded plaintext 64 MiB (67108864 bytes), minimum 2 + 12 + 1 + 3 = 18 bytes. Validate all arithmetic and counts before allocation or slicing; validate complete payload after authentication before returning any entries. Never use names as filesystem paths without destination-specific collision checks; viewer must not auto-extract, auto-run or fetch resources. No automatic external preview of decrypted data.

Readers reject unknown version/profile/suite, malformed lengths, truncated or appended bytes, and payloads beyond the cap before expensive KDF. No algorithm fallback. Wrong passwords and invalid authentication tags return the same authentication error. Do not overwrite existing user data on failure. Limit concurrent KDFs and prompt before opening untrusted files. Limit source reads to max + header + tag + one byte. Python reference operates in memory and is for tests only; production Rust should zeroize secrets where feasible, avoid plaintext temporary files, and use OS-protected buffers/files when needed. Memory zeroization is not a guarantee against compromised endpoints.

## Identity profile (experimental; opt-in Wallet build only)

Common prefix bytes [0:44] as above, profile = 2, suite = 1. Replace password-specific fields with 32-byte HPKE encapsulated key [44:76] and 48-byte HPKE ciphertext [76:124]. Payload begins at 124. HPKE RFC 9180 Base mode DHKEM(X25519, HKDF-SHA256) 0x0020, HKDF-SHA256 0x0001, ChaCha20Poly1305 0x0003. `info` = ASCII `SPY1/identity-hpke` plus NUL. Seal exactly one 32-byte randomly generated CEK with HPKE at sequence 0, AAD `SPY1/key-wrap` plus NUL plus header [0:76]. Seal payload with XChaCha20-Poly1305 using CEK and payload nonce, AAD `SPY1/payload` plus NUL plus [0:124]. No recipient identifier or public key stored in clear, only ephemeral encapsulation. One recipient per container. HPKE Base mode is not sender authentication; verify/pin recipient public key out of band. No financial signing keys or seed phrases are supplied to the file engine. Password and identity profiles are independent; no fallback. Existing password-only readers reject profile 2. Remote revocation cannot retract plaintext already disclosed. Document signatures and a network key directory are not specified. Recipient key binding is described below.

## Spyder ID recipient card (experimental integration profile)

This public card is not a `.spy` document. Binary length 136 bytes: magic ASCII `SPYKEY1` plus NUL (8), root Ed25519 public key (32), X25519 public key (32), Ed25519 signature (64). Signature input = ASCII `SPY1/recipient-card` plus NUL followed by first 72 card bytes. Canonical padded standard Base64 of 136 bytes is 184 ASCII characters. Verify exact length, canonical encoding, magic, signature and X25519 key validity; require the 64-hex-digit expected Spyder ID (root public key) obtained through an independently trusted channel. A valid card alone does not prove a human identity. A different valid card with an untrusted ID must not be silently accepted. The user may trim surrounding whitespace and normalize ASCII hex case at the UI boundary only.

Wallet v1 host adapter: require an unlocked authorized Wallet account, saved root binding, existing authenticated personal device certificate and a valid 24-word BIP39 root phrase matching that identity. The adapter obtains the phrase from the existing protected Keychain; no new credential or account is created. Use the existing canonical mnemonic UTF-8 as IKM in HKDF-SHA256, salt `com.spyder.wallet.root.v1`, info `spy-file-recipient-x25519.v1`, length 32. Interpret as raw X25519 private key. This is separate from identity signing, vault recovery and transaction keys. The root Ed25519 signing credential is used only to sign the public card (existing derivation info `identity-signing.v1`). No mnemonic or root private signing key is sent to the SPY SDK. The host derives the same SPY key after authorized restoration of the same mnemonic; shared root compromise compromises derived keys. This is not an independent recovery mechanism. Card verification is not document sender authentication. No automatic public key discovery, rotation or revocation is defined. One recipient per file. Cross-platform hosts must implement the same binding policy or accept a separately authenticated X25519 key.

## References
- https://www.rfc-editor.org/rfc/rfc9106.html (Argon2id)
- https://doc.libsodium.org/secret-key_cryptography/aead/chacha20-poly1305/xchacha20-poly1305_construction
- https://www.rfc-editor.org/rfc/rfc9180.html (identity profile; Appendix A.2.1 test vector)
