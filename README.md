# Paid Missions Escrow (v1 — Local Development Export)

> **Status: Local chain only · Not deployed · Not audited · No reward promised.**
> Do not use this contract with real funds, mainnet wallets, or production keys.

This repository contains the open-development snapshot of `MissionEscrow` (`contracts/MissionEscrow.sol`, commit `72e1629b`), its executable JavaScript model (`model/`), a chain-free mock for UI integration (`mock/escrow-mock.mjs`), Foundry and Node.js tests (`test-sol/`, `tests/`), pinned tool versions (`tools/PINS.md`), and a local-only deployment script (`script/DeployEscrowLocal.s.sol`, guarded to `chainId == 31337`).

## Fee rule
- The fee (`feeBps`, capped at deploy by `feeCapBps`) is deducted **only from the worker's paid portion** (`workerGets = workerPart - fee`), never from refunds to the buyer.
- `feeRecipient` is immutable at deployment; there is no unilateral platform redirect or drain function.

## Six v1 decisions applied
1. **No silent full payment & `fallbackBps < 10000`:** `fund()` reverts when `fallbackBps >= 10000` (with or without an arbiter); `silenceBps` is removed. After the review window with a silent buyer, `poke()` escalates to `State.Disputed` when an arbiter is set (never auto-pays by silence); if no arbiter is set, it applies the pre-signed `fallbackBps` (`< 10000`).
2. **Real 2-of-3 multisig test:** `test-sol/SixFixes.t.sol` verifies `resolve()` through a local 2-of-3 multisig contract.
3. **Signed `settle()` deadline & artifact binding:** `SETTLE_TYPEHASH` binds both `artifactHash` and `deadline`.
4. **Resubmit delay documented:** `docs/ESCROW_V1_ONE_PAGE.md` states there is no hidden cooldown; resubmitting before `submitBy` replaces `artifactHash` and restarts `reviewWindow`.
5. **Pull-credit fallback:** failed or low-gas transfers become `credits[to]`, retrievable via `withdraw()`; verified no funds are ever lost.
6. **Contract wallets (ERC-1271):** `_verifySig()` supports both strict EOA signatures and ERC-1271 `isValidSignature(bytes32,bytes)` for buyer and worker.

## Run tests locally
`forge-std` (v1.18.0) is vendored under `lib/forge-std/` so tests run offline out of the box:

```bash
node --test tests/*.test.mjs
FOUNDRY_OFFLINE=true forge test
```

## Licence
Code: **Apache-2.0** (`LICENSE`). Third-party `forge-std` licences are under `lib/forge-std/`.

Reports and notes that contributors hand in through AEGIS Hub (the folders reports/ and notes/) are under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).
