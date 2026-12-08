# Block 02 — контракт с командой SpiderBFT (требования, не существующий API)

Предоставить актуальные исходники chain и фиксированные test vectors. Wallet `SpiderCertifiedWalletClient` сейчас принимает данные авторизованного gateway; ни один field из gateway не должен сам по себе считаться доказательством.

| Объект | Необходимые сведения | Обязательные негативные тесты |
|---|---|---|
| Trust anchor | chain ID, genesis hash, trusted checkpoint, validator set/weight commitment | wrong chain, wrong genesis, stale/rollback checkpoint |
| Header/finality | canonical serialized header, domain-separated signing preimage, height/epoch/view, parent hash, state root, QC signatures and quorum rules | invalid signatures, duplicates, insufficient weight, wrong height/round, conflicting finalized block |
| Validator transition | proof from old finalized state to new validator set with exact activation rule | forged epoch, unauthorized set, missing intermediate proof |
| State proof | canonical keys, leaf/node encoding, hash algorithm, inclusion and absence proof, size limits | wrong key/value/root, malformed/oversize, missing non-membership, replay older root |
| Identity records | public ID, device cert, communication keys, revocation/rotation epoch, expiry policy | wrong owner, revoked device, stale key, missing required proof |
| SNS | claim/rename semantics, unique canonical labels, authorization, zero financial fee, anti-replay and spam controls | duplicate claim, collision, unauthorized rename, expired mutation, reserved name |
| Balances | canonical address key + SPD balance proof against finalized root | wrong address/token, overflow, stale height |

Proof providers are untrusted; at least two independently operated peers for availability. Reject unsupported protocol versions, malformed proofs, incorrect finality; never silently accept gateway output as verified. A cached verified identity may support established sessions under an explicit freshness/revocation policy; new trust decisions require current valid proof. Chain outages must not stop existing message transport merely due to inability to finalize a new block. Need policy for maximum proof staleness and UI behavior before production. No private keys in proof requests. No chat data on-chain. Exact wire schema to be chosen from the real SpiderBFT implementation, not invented here.
