# Spyder Universal Identity 1.0 — iOS / Web contract candidate
Status: Block 01 source implementation, December 25, 2026. Not deployed and not a production attestation.
Base: kepler-spider-main, 41a8a2406667141454637aaea200480420ea90dd.
This contract must be reviewed and implemented in the separate Web repository before enabling live native login. It does not replace the existing blockchain consensus protocol.

## 1. Stable identity and non-destructive upgrade

* Existing identities use the 32-byte Ed25519 public root key (lowercase 64-hex) derived by the existing SpyderCore BIP39 compatibility profile. Do not change its derivation, local Keychain service, account ID, device certificate role, vault owner, communication binding or recovery domains.
* Canonical network subject is the tuple (chain_id, genesis_hash, identity_id), encoded as an object. A local Keychain/account UUID, public name, email address, OAuth subject, Web record ID or passkey credential ID is not that subject. The same root key on two different genesis hashes is not automatically one network account.
* V1 in THIS iOS build supports only the existing names-devnet chain ID, with genesis taken from the bundled reviewed network config. Mainnet/future protocol must be explicitly reviewed, not selected using a remote login response.
* Migration is a read-only projection of the existing authorized local binding, rechecked against persisted metadata; no duplicate accounts, no database rewrite, no new secret storage. Existing users need no migration prompt. A missing or inconsistent binding fails closed for a unified ticket; prior restore and Pass compatibility flows remain available. Never link solely by matching e-mail/name.
* A confirmed active name is a registry alias, not an identity key. Account deletion/unpublishing cannot promise erasure of blockchain history. Old names must not redirect to a different subject without an explicit ownership check.
* Web draft records are separate from finalized identities and can be edited before registration. Existing Web accounts need explicit migration via proof of possession; do not assume Web local IDs/secret tokens are registry credentials.

## 2. Authority layers

1. Installation authorization and user presence: protected Keychain and current identity epoch; a local ticket never proves finality.
2. Registry identity/device: Light Node verifies the pinned validator set, certified state and freshness; a queued operation is not a confirmed identity. Device must be active with wallet role.
3. Web service session: scoped profile/Spaces access following server verification of a one-time proof. It cannot reveal seed, Pass, session ratchets, or authorize device enrollment, recovery, signatures or revocation.
4. Public Spaces/Card data: versioned editable records with separate object-level ACLs and explicit publication.

Never let a token or a mutable Web response become a source of network anchors, registry truth, device keys or crypto authority.

## 3. Native device sign-in V1 (implemented wire and iOS proof path)

Origin/audience: https://id.spyder.ac (RP ID id.spyder.ac; actual AASA, entitlement and credentials are Block 02).
Endpoint names below are the proposed versioned contract, not assertions that they already exist. The shared schema is openapi.json. Use JSON over reviewed HTTPS, exact origin, reject redirects on credential exchange, no caching, no logging credentials. Error bodies expose safe stable error codes only.

1. Explicit user gesture calls the native coordinator. It reads the existing authenticated device certificate, generates a 32-byte nonce with SecRandomCopyBytes and keeps a single attempt in memory tied to installation session epoch. It does not sign or enroll yet. No request to a Web endpoint is made in Block 01.
2. POST /api/v1/identity/device/challenge: request with version=1, account object, device_key, client_nonce. Server creates unique random challenge_id (16 bytes) and nonce (32 bytes), expires within 120s and binds all request fields. Atomically cap attempts and rate-limit. Account and device keys, genesis, nonces lowercase 64 hex; IDs 32 lowercase hex; nonzero. Do not reveal identity existence through differing public errors.
3. Response challenge includes audience=https://id.spyder.ac, purpose=native_device_signin, exact request fields and issued_ms/expires_ms (UTC epoch integer milliseconds, JS safe range). Client rejects mismatch, future issuance, expiry, invalid lengths, untrusted network, inactive device, changed session. Client performs independently verified fresh Light Node account_setup and explicit device-owner authentication. Only the enrolled wallet device key signs. A canceled or failed attempt is consumed locally; no proof delivery after lock/background/account change. No arbitrary message signing or key export.
4. Canonical signed message:
   - ASCII SPYDER/UNIVERSAL/DEVICE-SIGNIN/V1 followed by NUL (00)
   - version byte 01
   - in exact order: audience, purpose, account.chain_id, account.genesis_hash, account.identity_id, device_key, client_nonce, challenge_id, nonce; each encoded as UInt16 big-endian UTF-8 byte length followed by UTF-8 bytes (hex fields are ASCII, not raw hex decoding).
   - issued_ms then expires_ms, UInt64 big-endian.
   - Ed25519 signature lowercase 128 hex. The independent fixture is test-vector-v1.json; its keys are public test keys only.
5. POST /api/v1/identity/device/exchange: challenge + signature. Server MUST lookup server-issued challenge, compare every field to stored data; independently verify exact trusted network and fresh registered wallet device, validate signature against registry device public key, expiry/purpose/audience and consume challenge once in a transaction before issuing one session. A retry after uncertain response requires new attempt, not duplicate grant. Never accept proof based on a local device certificate alone. Only the origin's service endpoint may exchange, not arbitrary caller-supplied URLs. A session is not proof of finality.
6. Response descriptor binds account/device/challenge/session_id, issuance/expiry, explicit scopes subset of profile.read, profile.write, spaces.read, spaces.write. Native access token separate opaque value, short-lived (max 15 min), no refresh in V1 native proof flow; keep in memory, never UserDefaults/logs or public profile. Validate descriptor against exact proof, original local epoch and the in-memory attempt deadline before publishing; the coordinator consumes the awaiting exchange once. Cancel the coordinator and discard tokens on background, logout or account change when attaching the HTTP/UI in Block 02. Server validates token and active device at protected endpoints; revocation invalidates sessions. Web sessions use distinct HttpOnly/Secure cookies with CSRF protection; do not send native token in URLs. Object ACLs always enforced server-side; no scope grants privileged crypto actions or private Pass/chat data.
7. POST /api/v1/identity/session/logout: revoke exact service session; local cancellation immediately invalidates use even if remote unavailable. Implement server-side expiry/revocation/rotation independently. Never use logout to delete Keychain, Pass or history.

The V1 proof is explicitly native sign-in only. Do not reuse it for QR web approval, passkey enrollment, blockchain operations, account recovery or document signing. QR requires separate purpose, cross-device binding and clear displayed origin, implemented in Block 02/03. Current iOS coordinator has no network exchange wired to UI and does not automatically run at startup.

## 4. Passkey and provider logins: coordinated future implementation

For Google/Apple OIDC, verify issuer, audience, signature, expiry, nonce, state, PKCE and stable provider subject (not email); explicit linking under strong current proof. Email OTP must be short-lived, single-use, throttled, and not expose account existence. Provider login may authorize limited service drafts, not chain ownership.

Passkey registration and assertion: verified RP ID/origin, one-use challenge, user verification required, rate limits, secure storage of credential public key and ID, explicit binding to existing subject. Never use passkey public key as Ed25519 ID, reinterpret P-256 bytes as Ed25519, or assume access to authenticator private keys. PRF/credential sync support varies; do not build recovery on an untested extension.

For web-first onboarding without existing ID, a real cryptographic controller and a viable recovery plan are mandatory. The currently supplied registry derives identity from Ed25519 root and accepts explicit signed operations. No native passkey-controlled account is claimed supported. Review an additive versioned controller/delegation and recovery protocol with the current blockchain repository; if unavailable, create only limited service drafts and keep finalization pending. Do not let OAuth/email/service session alone enroll wallets or take control. Existing iOS seed-backed IDs remain fully supported.

Recovery: existing 24-word recovery remains; optional independently preauthorized recovery factor(s) for new formats and second device. Losing all factors can be irrecoverable. No backend backdoor, escrow of plaintext seed, or recovery of messages/passwords implied by ID recovery.

## 5. Implementation/acceptance and parallel development

Current Block 01 only ships the typed shared contract, canonical byte codec, native device proof producer, compatibility projection, fresh registry adapter, local session lease policy, portable tests and independent vector. It neither enables new onboarding options nor touches the existing app routes. Web provider auth, passkey runtime, challenge HTTP exchange and cross-device recovery remain Blocks 02/03 and require actual web/blockchain implementation.

Web and iOS owners must agree on exact schema, fixture and status mapping before enabling production. An incompatible endpoint returns unavailable; do not silently fallback to local web accounts or change user identity. Reject unknown contract versions. Test valid flow, cross-genesis and alternate account/device/nonce rejection, malformed audience, expiry, replay, stale session, provider-link collision, denial of revoked devices, backend outage, and actual two-device use.

Keep existing signed-app Bundle ID, Keychain groups, settings, Genesis law/policies, Pass, Messenger, extensions status, Rust and GitHub workflows intact. No finance or group chats. No Cloudflare messenger fallback.
