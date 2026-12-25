// The MOCK for the Hub's Paid Missions screens (card item 3): the escrow's interface with no chain behind it. Same calls, same refusals, same splits as the model,
// because it IS the model, with a clock the screen can move and answers that are plain JSON (whole numbers as decimal strings).
// HARD LIMITS said in every answer: no chain, no key, no money. Amounts are TEST UNITS of a pretend token; a screen must not show them as money or value.
import { Escrow, Revert, STATE, TestToken, signAs, NO_ARBITER, TERM_FIELDS } from "../model/escrow-model.mjs";
import { describeDeal } from "../model/escrow-view.mjs";

export const MOCK_NOTICE = "MOCK: no chain, no key, no money. Amounts are test units and are not money or value.";
const plain = (v) => (typeof v === "bigint" ? v.toString() : Array.isArray(v) ? v.map(plain) : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, plain(x)])) : v);
const NUMERIC = ["amount", "feeBps", "fundBy", "submitBy", "reviewWindow", "arbiterWindow", "fallbackBps", "salt"];

export function createMockEscrow({ feeCapBps = 500, startAt = 1_800_000_000, accounts = ["buyer-1", "worker-1", "arbiter-1"], testUnits = 1_000_000 } = {}) {
  const token = new TestToken(), HERE = "mock-escrow", FEE = "mock-fee-recipient";
  const escrow = new Escrow({ token, feeRecipient: FEE, feeCapBps: BigInt(feeCapBps), chainId: "mock", address: HERE });
  let now = BigInt(startAt);
  for (const a of accounts) { token.mint(a, BigInt(testUnits)); token.approve(a, HERE, BigInt(testUnits) * 1000n); }
  const answer = (run) => { try { return { ok: true, notice: MOCK_NOTICE, now: now.toString(), ...plain(run() ?? {}) }; } catch (e) { if (!(e instanceof Revert)) throw e; return { ok: false, notice: MOCK_NOTICE, now: now.toString(), code: e.code }; } };
  const terms = (t) => Object.fromEntries(TERM_FIELDS.map((k) => [k, NUMERIC.includes(k) ? BigInt(t[k]) : k === "arbiter" ? t[k] ?? NO_ARBITER : t[k]]));
  const deal = (id) => ({ deal: describeDeal(escrow, id, now) });
  return {
    notice: MOCK_NOTICE, feeCapBps, feeRecipient: FEE,
    /** The screen's clock. */
    now: () => now.toString(), advance: (seconds) => { now += BigInt(seconds); return now.toString(); },
    /** The worker's signature over the terms, as the worker's wallet would give it. In the mock it is a plain object; nothing secret exists here. */
    signTerms: (worker, t) => signAs(worker, escrow.dealId(terms(t))),
    signSettle: (who, id, artifactHash, workerBps, deadline) => signAs(who, escrow.settleDigest(id, artifactHash ?? null, BigInt(workerBps), BigInt(deadline))),
    fund: (caller, t, workerSig) => answer(() => deal(escrow.fund(caller, terms(t), workerSig, now))),
    submit: (caller, id, artifactHash) => answer(() => { escrow.submit(caller, id, artifactHash, now); return deal(id); }),
    accept: (caller, id, artifactHash) => answer(() => { escrow.accept(caller, id, artifactHash); return deal(id); }),
    dispute: (caller, id) => answer(() => { escrow.dispute(caller, id, now); return deal(id); }),
    resolve: (caller, id, workerBps) => answer(() => { escrow.resolve(caller, id, BigInt(workerBps), now); return deal(id); }),
    release: (caller, id) => answer(() => { escrow.release(caller, id); return deal(id); }),
    settle: (caller, id, artifactHash, workerBps, deadline, buyerSig, workerSig) => answer(() => { escrow.settle(caller, id, artifactHash ?? null, BigInt(workerBps), BigInt(deadline), buyerSig, workerSig, now); return deal(id); }),
    poke: (caller, id) => answer(() => { escrow.poke(caller, id, now); return deal(id); }),
    withdraw: (caller) => answer(() => { escrow.withdraw(caller); return {}; }),
    /** Reads: one deal as a screen needs it, and an account's test units (held and waiting as a credit). */
    deal: (id) => answer(() => deal(id)),
    account: (who) => answer(() => ({ account: who, test_units: token.balanceOf(who), credit: escrow.creditOf(who) })),
    events: () => plain(escrow.events),
    /** For a screen that must show a refused payment: make the pretend token refuse one account, or pay it again. */
    refusePaymentsTo: (who, on = true) => { if (on) token.frozen.add(who); else token.frozen.delete(who); },
    STATES: Object.values(STATE),
  };
}
