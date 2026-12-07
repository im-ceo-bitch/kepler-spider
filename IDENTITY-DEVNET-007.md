# Spyder ID — nonfinancial pairing (research)

Open Wallet identity, unlock, show device public key. Use only a synthetic/test
identity on the lab network. On Root, sync certified state and create the Wallet
pairing template for this key. Independently compare the genesis and controller
key shown by your trusted Root. Paste template, enter both expected keys, approve
local device authentication. Share the signed public JSON request to Root. Root
checks the full device key and proof, signs with its controller and submits a
zero-fee Identity Operation. Verify the finalized record in Root after sync.

No seed, wallet signing key, or private device credential is exported. A request
or queue receipt is not finality. No existing vault or wallet state is migrated.
The existing local identity API stays compatible. This adapter does not provide
Wallet-side independent finality or network session authorization yet; the shared
API also supports Kelvin role, but the standalone Kelvin app was not supplied.
