# Spyder Messenger · source candidate

The active iOS target has four tabs. Chats and Contacts share a navigation implementation with independent paths. Spider Pass has its own unlock boundary. Spider ID is the default home. Calls remain hidden. Group chats, the old Wallet UI and payment SDKs are outside this release. The shared Rust chain still contains financial primitives.

The application keeps the bundle identifier `com.spyder.wallet`, the existing Keychain access groups and BIP-39 recovery. A local ID can exist before device registration and name confirmation. The plain Debug project does not link the native Messenger engine. The native candidate adds SPYDER_MESSENGER_V2, Apple bridge sources and the Rust XCFramework. A reviewed network configuration and live service acceptance are still required. There is no legacy fallback.

## Verification

Run the portable checks from the repository root.

```sh
python3 ci/verify_repo.py
python3 ci/verify_production_snapshot.py
python3 -m unittest discover -v -s ci/tests
python3 -m unittest discover -v -s tests
node --test tests/*.test.mjs
```

Follow [the Mac validation guide](qa/NativeExperience/README.md) for the separate simulator, Rust and device checks. See [the candidate change ledger](docs/native-experience-1.0/source-review.json) for hash changes. Hashes only check source consistency. Public release remains blocked by [the Messenger gates](docs/messenger/block10/release-status.json) and [the identity gates](docs/universal-identity/RELEASE_GATE_V1.json). Historical setup and Wallet documents do not describe the active product.
