# Paid Missions Escrow v1

Status: local development only (`chainId 31337`). Not deployed on any public network, not audited, and not intended for real funds or production keys.

## Shape
One immutable contract for one ERC-20 token (fixed at deployment). No owner, no admin, no pause, no upgrade, no rescue, no fee setter, and no editable allowlist. Three immutable constants: `token`, `feeRecipient`, and `feeCapBps`.

A deal is defined by its `Terms`, signed off-chain by the worker (EIP-712, domain includes `chainId` and contract address) and accepted by the buyer on funding. The deal id is the hash of the terms; each deal id can exist once.

**Terms:** `buyer`, `worker`, `amount`, `feeBps` (at most `feeCapBps`), `termsHash`, `fundBy`, `submitBy`, `reviewWindow`, `arbiter` (optional), `arbiterWindow`, `fallbackBps` (strictly `< 10000`), and `salt`.

**States on chain:** `Funded` -> `Submitted` -> `Disputed`; each open state can end in `Closed` (final).

## Calls and money movement
| Call | Who | When | Effect |
|---|---|---|---|
| `fund(terms, workerSig)` | buyer | before `fundBy` | Pulls exactly `amount`, verified by balance before/after |
| `submit(id, artifactHash)` | worker | `Funded` or `Submitted`, before `submitBy` | Records `artifactHash` and restarts the `reviewWindow` clock |
| `accept(id, artifactHash)` | buyer | `Submitted` or `Disputed` | Pays worker (`amount - fee`) and `feeRecipient` (`fee`) only if `artifactHash` matches |
| `dispute(id)` | buyer | `Submitted`, inside `reviewWindow` | Moves to `Disputed`; if no arbiter is set, closes at `fallbackBps` |
| `resolve(id, workerBps)` | arbiter | `Disputed`, inside `arbiterWindow` | Splits between buyer and worker only |
| `release(id)` | worker | any open state | Refunds 100% to buyer, no fee |
| `settle(id, artifactHash, workerBps, deadline, buyerSig, workerSig)` | anyone holding both signatures | any open state, before `deadline` | Executes the split signed by both for the current `artifactHash` |
| `poke(id)` | anyone | window expired | `Funded` past `submitBy`: full refund. `Submitted` past `reviewWindow`: escalates to `Disputed` if arbiter is set, or closes at `fallbackBps` if no arbiter. `Disputed` past `arbiterWindow`: closes at `fallbackBps` |
| `withdraw()` | party with credit | anytime | Withdraws that party's own pull-credit |

## Key guarantees
- **Fee rule:** `workerPart = amount * workerBps / 10000`, `fee = workerPart * feeBps / 10000`, `toWorker = workerPart - fee`, `toBuyer = amount - workerPart`. Fees are deducted **only from the worker part**, never from buyer refunds.
- **Buyer silence:** never auto-pays in full. `fund()` reverts when `fallbackBps >= 10000` (with or without an arbiter). `poke()` escalates to `Disputed` when an arbiter is set, or applies the pre-signed `fallbackBps` (< 10000) when no arbiter is named.
- **Resubmit behavior:** there is no hidden cooldown. Resubmitting before `submitBy` replaces `artifactHash` and restarts `reviewWindow`; `accept()` and `settle()` always bind to the exact `artifactHash` checked by the buyer.
- **Pull-credit fallback:** if a token transfer fails (frozen address or low-gas call), the amount is recorded in `credits[to]` and the deal still closes. No funds are lost; the owed party retrieves them with `withdraw()`.
- **Contract wallets (ERC-1271):** `_verifySig()` accepts strict EOA signatures (65 bytes, low `s`, `v` 27/28) and ERC-1271 `isValidSignature(bytes32,bytes)` contract wallets for both buyer and worker.
- **No privileged functions:** the arbiter can only split between buyer and worker and can never pay itself.

## What this contract does not solve
- An arbiter can be wrong or compromised; it can only choose the split between the two named parties.
- If the underlying token issuer freezes the escrow contract itself, exits convert to pull-credits until transfers resume.
- Submitting on chain requires gas in the chain's native asset for the worker transaction.
