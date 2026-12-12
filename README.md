# Spider Messenger — source candidate

The iOS application uses three tabs: Chats, Spider Pass and Spider ID. The former Wallet UI, payment SDKs and financial app modules are excluded from the active iOS target. This update archives unused legacy material under `DELETE ME`.

The existing bundle identifier `com.spyder.wallet`, identity Keychain, BIP-39 recovery and shared blockchain verification remain unchanged for compatibility. The shared research chain still contains financial primitives; it is not a standalone identity-only library. The Messenger network candidate remains blocked for production; see `SPLIT_STATUS_RU.md` and `docs/messenger/block10/release-status.json`.

Run `python3 ci/verify_repo.py` for the host static checks. Xcode/device tests and actual network acceptance are still required. Historical candidate checks are not release attestations.
