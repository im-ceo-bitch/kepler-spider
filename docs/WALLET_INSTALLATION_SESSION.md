# Spyder Wallet — installation session and recovery

This overlay is based on the uploaded kepler-spider-main.zip, the cumulative SPP final Wallet overlay and the pairing-build-fix-v2 overlay. It does not change the GitHub workflow, entitlements, bundle identifier, wallet derivation, blockchain, or persisted seed formats.

## First launch and upgrades
- Full deletion of the app removes the installation's UserDefaults session marker and metadata. Retained device-bound Keychain seeds are listed only under explicit Keychain recovery, not automatically activated. Offload (which retains app data) and ordinary app upgrades are intentionally different from deletion.
- Existing installations with valid legacy metadata and selection migrate their current session; a new session is written only after the user completes first-time setup.
- Restoring a local key requires selection and a successful user-presence-protected Keychain read. Backgrounding or cancellation invalidates the attempt. Other retained keys remain outside the authorized list. Creating a new wallet never overwrites the old primary key.
- 24-word BIP39 restoration remains available, with 12-word legacy import and opt-in iCloud Keychain backup. Re-importing the same seed may create a separate local account record, with the same financial addresses.
- Wallet-specific background tasks are gated by completed setup and unlock state.

## QR transfer (test wallets only)
Both devices need this update. On the receiver choose QR recovery. On the sender open wallet Security -> QR transfer. Compare the request verification code in person, authorize access to the selected seed on the old device, scan the encrypted response on the new device and compare the response confirmation code in person. The distinct SPW1 protocol uses ephemeral X25519, HKDF-SHA256 and AES-GCM with request binding, five-minute expiry and receiver-side single consumption. The delegated SPP1 Wallet -> Kelvin protocol is unchanged. No server or plaintext seed QR is used. The full secret is transferred only inside the encrypted payload; the old device retains its key. This transfer grants full financial access, and is not device revocation or delegated access. It requires device-level and security acceptance before real funds are supported.

## Acceptance checklist
1. Upgrade an existing installation; existing session and wallets remain available.
2. Delete (not offload) app and reinstall; welcome screen appears even when local Keychain retains keys. Relaunch twice without signing in; welcome remains.
3. Choose local Keychain, cancel system auth, confirm no sign-in. Retry and select one retained wallet; complete setup. Verify original public addresses. Other retained accounts remain recoverable, not active.
4. Delete/reinstall again; create and complete a new wallet; confirm new 24-word seed and different addresses; older keys remain recoverable via Add Account.
5. Restore a test seed; verify addresses. Test QR between two updated devices, cancellation, wrong verification code, expired request, and replay rejection.
6. Verify normal relaunch and TestFlight upgrade preserve the authorized session. Verify app lock, transaction authorization, and background protection.

Scope: wallet session and financial account selection; existing device-wide chat/Vault/PersonalIdentityStore credentials are not re-namespaced by this overlay. An existing SPP certificate can no longer be presented as the selected wallet's certificate if the identity does not match, but enrollment of multiple SPP root credentials is not implemented here. Existing app-wide data is retained. No full iOS SDK, Xcode archive, physical Keychain or QR camera acceptance is available in the Linux environment.
