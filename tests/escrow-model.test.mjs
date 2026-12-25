// The rules of ESCROW_V1_ONE_PAGE.md on the executable model: every path, the count of signed acts, and one hand-written attack per known class.
// Model level only: these prove the RULES. The same attacks are written again against the contract when it exists.
import test from "node:test";
import assert from "node:assert/strict";
const { BPS, Escrow, NO_ARBITER, Revert, STATE, TestToken, signAs } = await import(process.env.ESCROW_MODEL ?? "../model/escrow-model.mjs"); // ESCROW_MODEL: a broken copy, to prove these tests can fail

const DAY = 86400n, T0 = 1_800_000_000n, BUYER = "0xB", WORKER = "0xW", ARBITER = "0xA", PLATFORM = "0xFEE", STRANGER = "0xS", HERE = "0xESCROW";
function world({ feeCapBps = 500n, chainId = 31337, address = HERE } = {}) {
  const token = new TestToken(), escrow = new Escrow({ token, feeRecipient: PLATFORM, feeCapBps, chainId, address });
  token.mint(BUYER, 1_000_000n); token.approve(BUYER, address, 1_000_000n);
  const terms = (over = {}) => ({ buyer: BUYER, worker: WORKER, amount: 100_000n, feeBps: 200n, termsHash: "terms-1", fundBy: T0 + DAY, submitBy: T0 + 10n * DAY, reviewWindow: 3n * DAY,
    arbiter: ARBITER, arbiterWindow: 7n * DAY, fallbackBps: 5000n, salt: 1n, ...over });
  const fund = (t = terms(), now = T0) => escrow.fund(t.buyer, t, signAs(t.worker, escrow.dealId(t)), now);
  const bal = (...who) => who.map((a) => token.balanceOf(a));
  return { token, escrow, terms, fund, bal };
}
const reverts = (run, code) => assert.throws(run, (e) => e instanceof Revert && e.code === code, code);

test("happy path: fund, submit, accept. Worker is paid the amount minus the fee, the fee goes to its recipient, nothing stays", () => {
  const w = world(), id = w.fund();
  assert.deepEqual(w.bal(BUYER, HERE), [900_000n, 100_000n]);
  w.escrow.submit(WORKER, id, "art-1", T0 + DAY);
  w.escrow.accept(BUYER, id, "art-1");
  assert.deepEqual([w.escrow.stateOf(id), ...w.bal(WORKER, PLATFORM, BUYER, HERE)], [STATE.CLOSED, 98_000n, 2_000n, 900_000n, 0n]);
  // Signed acts counted: buyer approve + fund + accept = 3 (2 where the token takes a permit inside fund); worker signature + submit = 2.
});

test("every other exit pays exactly what the terms say", () => {
  const cases = [
    ["worker never delivers: after submitBy a stranger pokes, all back", (w, id) => { reverts(() => w.escrow.poke(STRANGER, id, T0 + 10n * DAY), "NOT_DUE"); w.escrow.poke(STRANGER, id, T0 + 10n * DAY + 1n); }, [0n, 0n, 1_000_000n]],
    ["buyer silent after a delivery: escalates to arbiter, arbiter silent applies fallbackBps", (w, id) => { w.escrow.submit(WORKER, id, "a", T0 + DAY); reverts(() => w.escrow.poke(STRANGER, id, T0 + 4n * DAY), "NOT_DUE"); w.escrow.poke(STRANGER, id, T0 + 4n * DAY + 1n); w.escrow.poke(STRANGER, id, T0 + 11n * DAY + 2n); }, [49_000n, 1_000n, 950_000n]],
    ["dispute, the arbiter splits 30 to the worker", (w, id) => { w.escrow.submit(WORKER, id, "a", T0 + DAY); w.escrow.dispute(BUYER, id, T0 + 2n * DAY); w.escrow.resolve(ARBITER, id, 3000n, T0 + 3n * DAY); }, [29_400n, 600n, 970_000n]],
    ["dispute, the arbiter never answers: fallbackBps after its window", (w, id) => { w.escrow.submit(WORKER, id, "a", T0 + DAY); w.escrow.dispute(BUYER, id, T0 + 2n * DAY); reverts(() => w.escrow.poke(STRANGER, id, T0 + 9n * DAY), "NOT_DUE"); w.escrow.poke(STRANGER, id, T0 + 9n * DAY + 1n); }, [49_000n, 1_000n, 950_000n]],
    ["dispute, then the buyer accepts after all", (w, id) => { w.escrow.submit(WORKER, id, "a", T0 + DAY); w.escrow.dispute(BUYER, id, T0 + 2n * DAY); w.escrow.accept(BUYER, id, "a"); }, [98_000n, 2_000n, 900_000n]],
    ["the worker gives the job back", (w, id) => { w.escrow.release(WORKER, id); }, [0n, 0n, 1_000_000n]],
    ["both sign a split of 60", (w, id) => { const dl = T0 + DAY; const d = w.escrow.settleDigest(id, null, 6000n, dl); w.escrow.settle(STRANGER, id, null, 6000n, dl, signAs(BUYER, d), signAs(WORKER, d), T0); }, [58_800n, 1_200n, 940_000n]],
  ];
  for (const [name, run, expected] of cases) {
    const w = world(), id = w.fund();
    run(w, id);
    assert.deepEqual([w.escrow.stateOf(id), ...w.bal(WORKER, PLATFORM, BUYER), w.token.balanceOf(HERE)], [STATE.CLOSED, ...expected, 0n], name);
  }
  // No arbiter in the terms: a dispute applies the fallback at once.
  const w = world(), id = w.fund(w.terms({ arbiter: NO_ARBITER, arbiterWindow: 0n, fallbackBps: 2500n }));
  w.escrow.submit(WORKER, id, "a", T0 + DAY); w.escrow.dispute(BUYER, id, T0 + 2n * DAY);
  assert.deepEqual([w.escrow.stateOf(id), ...w.bal(WORKER, PLATFORM, BUYER, HERE)], [STATE.CLOSED, 24_500n, 500n, 975_000n, 0n]);
});

test("who may call what: every call by the wrong party, in the wrong state or at the wrong time is refused and changes nothing", () => {
  const w = world(), id = w.fund(), before = () => JSON.stringify([[...w.escrow.deals], [...w.token.balances]], (k, v) => (typeof v === "bigint" ? String(v) : v)), snap = before();
  const d = w.escrow.settleDigest(id, null, 6000n, T0 + DAY);
  const refused = [
    [() => w.escrow.submit(BUYER, id, "a", T0), "NOT_WORKER"], [() => w.escrow.submit(STRANGER, id, "a", T0), "NOT_WORKER"], [() => w.escrow.submit(WORKER, id, "a", T0 + 10n * DAY + 1n), "TOO_LATE"], [() => w.escrow.submit(WORKER, id, "", T0), "BAD_HASH"],
    [() => w.escrow.accept(BUYER, id, "a"), "BAD_STATE"], [() => w.escrow.dispute(BUYER, id, T0), "BAD_STATE"], [() => w.escrow.resolve(ARBITER, id, 1n, T0), "BAD_STATE"], [() => w.escrow.release(BUYER, id), "NOT_WORKER"],
    [() => w.escrow.release(PLATFORM, id), "NOT_WORKER"], [() => w.escrow.poke(PLATFORM, id, T0), "NOT_DUE"], [() => w.escrow.withdraw(PLATFORM), "NO_CREDIT"], [() => w.escrow.settle(PLATFORM, id, null, 6000n, T0 + DAY, signAs(BUYER, d), signAs(PLATFORM, d), T0), "BAD_SIGNATURE"],
    [() => w.escrow.settle(PLATFORM, id, null, 6000n, T0 + DAY, signAs(BUYER, d), null, T0), "BAD_SIGNATURE"], [() => w.escrow.settle(WORKER, id, null, 7000n, T0 + DAY, signAs(BUYER, d), signAs(WORKER, d), T0), "BAD_SIGNATURE"], [() => w.escrow.settle(WORKER, id, null, 10001n, T0 + DAY, null, null, T0), "BAD_SPLIT"],
    [() => w.escrow.settle(STRANGER, id, null, 6000n, T0 + DAY, signAs(BUYER, d), signAs(WORKER, d), T0 + DAY + 1n), "TOO_LATE"],
    [() => w.escrow.settle(STRANGER, id, "other", 6000n, T0 + DAY, signAs(BUYER, d), signAs(WORKER, d), T0), "OTHER_ARTIFACT"],
    [() => w.escrow.poke(STRANGER, "no-such-deal", T0), "NOT_OPEN"],
  ];
  for (const [run, code] of refused) { reverts(run, code); assert.equal(before(), snap, code + " changed nothing"); }
  w.escrow.submit(WORKER, id, "a", T0 + DAY);
  for (const [run, code] of [[() => w.escrow.accept(WORKER, id, "a"), "NOT_BUYER"], [() => w.escrow.accept(STRANGER, id, "a"), "NOT_BUYER"], [() => w.escrow.dispute(WORKER, id, T0 + DAY), "NOT_BUYER"],
    [() => w.escrow.dispute(BUYER, id, T0 + 4n * DAY + 1n), "TOO_LATE"], [() => w.escrow.resolve(ARBITER, id, 1n, T0 + DAY), "BAD_STATE"]]) reverts(run, code);
  w.escrow.dispute(BUYER, id, T0 + 2n * DAY);
  for (const [run, code] of [[() => w.escrow.resolve(BUYER, id, 0n, T0 + 3n * DAY), "NOT_ARBITER"], [() => w.escrow.resolve(PLATFORM, id, 0n, T0 + 3n * DAY), "NOT_ARBITER"], [() => w.escrow.resolve(ARBITER, id, 10001n, T0 + 3n * DAY), "BAD_SPLIT"],
    [() => w.escrow.resolve(ARBITER, id, 1n, T0 + 9n * DAY + 1n), "TOO_LATE"], [() => w.escrow.submit(WORKER, id, "b", T0 + 3n * DAY), "BAD_STATE"], [() => w.escrow.dispute(BUYER, id, T0 + 3n * DAY), "BAD_STATE"]]) reverts(run, code);
  w.escrow.resolve(ARBITER, id, 5000n, T0 + 3n * DAY);
  for (const run of [() => w.escrow.accept(BUYER, id, "a"), () => w.escrow.release(WORKER, id), () => w.escrow.poke(STRANGER, id, T0 + 99n * DAY), () => w.escrow.resolve(ARBITER, id, 1n, T0 + 3n * DAY)]) reverts(run, "NOT_OPEN");
});

test("terms the contract refuses at funding", () => {
  const w = world(), t = w.terms, sign = (x) => signAs(x.worker, w.escrow.dealId(x));
  const bad = [[t({ feeBps: 501n }), "BAD_TERMS"], [t({ amount: 0n }), "BAD_TERMS"], [t({ fallbackBps: 10000n }), "BAD_TERMS"], [t({ arbiter: NO_ARBITER, arbiterWindow: 0n, fallbackBps: 10000n }), "BAD_TERMS"], [t({ fallbackBps: 10001n }), "BAD_TERMS"], [t({ worker: BUYER }), "BAD_PARTY"], [t({ worker: PLATFORM }), "BAD_PARTY"],
    [t({ arbiter: PLATFORM }), "BAD_ARBITER"], [t({ arbiter: BUYER }), "BAD_ARBITER"], [t({ arbiter: WORKER }), "BAD_ARBITER"], [t({ fundBy: T0 - 1n }), "BAD_TIME"], [t({ submitBy: T0 + DAY }), "BAD_TIME"], [t({ submitBy: T0 + 400n * DAY }), "BAD_TIME"],
    [t({ reviewWindow: 0n }), "BAD_TIME"], [t({ reviewWindow: 366n * DAY }), "BAD_TIME"], [t({ arbiterWindow: 0n }), "BAD_TIME"], [t({ arbiter: NO_ARBITER }), "BAD_TIME"], [t({ amount: 100 }), "BAD_TERMS"], [{ ...t(), extra: 1 }, "BAD_TERMS"]];
  for (const [x, code] of bad) reverts(() => w.escrow.fund(BUYER, x, sign(x), T0), code);
  reverts(() => w.escrow.fund(BUYER, t({ amount: 2_000_000n }), sign(t({ amount: 2_000_000n })), T0), "TRANSFER_FAILED");
  assert.deepEqual([w.escrow.deals.size, ...w.bal(BUYER, HERE)], [0, 1_000_000n, 0n]);
});

// ---- One attack per known class ----
test("ATTACK reentrancy: a token that calls back into the escrow while it is being paid gets nothing twice", () => {
  for (const swallow of [true, false]) {
    const w = world(), id = w.fund(), id2 = w.fund(w.terms({ salt: 2n }));
    w.escrow.submit(WORKER, id, "a", T0 + DAY); w.escrow.submit(WORKER, id2, "a", T0 + DAY);
    let tried = 0;
    w.token.onTransfer = (from, to) => { if (from !== HERE || to !== WORKER) return; tried++;
      const again = () => { w.escrow.accept(BUYER, id, "a"); }, other = () => { w.escrow.poke(WORKER, id2, T0 + 99n * DAY); }, credit = () => { w.escrow.withdraw(WORKER); };
      for (const call of [again, other, credit]) { if (swallow) reverts(call, "REENTERED"); else call(); } };
    if (swallow) { w.escrow.accept(BUYER, id, "a"); assert.deepEqual([w.escrow.stateOf(id), w.escrow.stateOf(id2), ...w.bal(WORKER, PLATFORM, HERE)], [STATE.CLOSED, STATE.SUBMITTED, 98_000n, 2_000n, 100_000n]); }
    else { reverts(() => w.escrow.accept(BUYER, id, "a"), "REENTERED"); assert.deepEqual([w.escrow.stateOf(id), w.escrow.stateOf(id2), ...w.bal(WORKER, PLATFORM, HERE)], [STATE.SUBMITTED, STATE.SUBMITTED, 0n, 0n, 200_000n], "the whole call went back"); }
    assert.equal(tried, 1);
  }
});

test("ATTACK replay on another chain or contract: terms and settlements signed for one are worth nothing on the other", () => {
  const a = world(), t = a.terms(), sigA = signAs(WORKER, a.escrow.dealId(t));
  for (const other of [world({ chainId: 1 }), world({ address: "0xOTHER" })]) {
    other.token.approve(BUYER, other.escrow.address, 1_000_000n);
    reverts(() => other.escrow.fund(BUYER, t, sigA, T0), "BAD_SIGNATURE");
    const id = other.fund(t), idA = a.escrow.dealId(t);
    assert.notEqual(id, idA);
    const digestA = a.escrow.settleDigest(idA, null, 0n, T0 + DAY);
    reverts(() => other.escrow.settle(BUYER, id, null, 0n, T0 + DAY, signAs(BUYER, digestA), signAs(WORKER, digestA), T0), "BAD_SIGNATURE");
  }
});

test("ATTACK signature reuse: one worker signature funds one deal once; a settlement signature fits one deal and one split", () => {
  const w = world(), t = w.terms(), sig = signAs(WORKER, w.escrow.dealId(t)), id = w.escrow.fund(BUYER, t, sig, T0);
  reverts(() => w.escrow.fund(BUYER, t, sig, T0), "EXISTS");
  reverts(() => w.escrow.fund(BUYER, w.terms({ amount: 900_000n }), sig, T0), "BAD_SIGNATURE"); // the same signature under bigger terms
  w.escrow.release(WORKER, id);
  reverts(() => w.escrow.fund(BUYER, t, sig, T0), "EXISTS"); // a closed deal's terms cannot be funded again: the buyer cannot be made to pay twice with one signature
  const id2 = w.fund(w.terms({ salt: 2n })), id3 = w.fund(w.terms({ salt: 3n })), d2 = w.escrow.settleDigest(id2, null, 0n, T0 + DAY);
  reverts(() => w.escrow.settle(BUYER, id3, null, 0n, T0 + DAY, signAs(BUYER, d2), signAs(WORKER, d2), T0), "BAD_SIGNATURE");
  reverts(() => w.escrow.settle(BUYER, id2, null, 1n, T0 + DAY, signAs(BUYER, d2), signAs(WORKER, d2), T0), "BAD_SIGNATURE");
  w.escrow.settle(STRANGER, id2, null, 0n, T0 + DAY, signAs(BUYER, d2), signAs(WORKER, d2), T0);
  reverts(() => w.escrow.settle(STRANGER, id2, null, 0n, T0 + DAY, signAs(BUYER, d2), signAs(WORKER, d2), T0), "NOT_OPEN");
  // Bound to current artifactHash and deadline: resubmitting another text invalidates the prior settle signature, and expiry refuses it.
  const id4 = w.fund(w.terms({ salt: 4n }));
  w.escrow.submit(WORKER, id4, "v1", T0 + DAY);
  const d4 = w.escrow.settleDigest(id4, "v1", 5000n, T0 + 2n * DAY);
  w.escrow.submit(WORKER, id4, "v2", T0 + DAY + 1n);
  reverts(() => w.escrow.settle(STRANGER, id4, "v1", 5000n, T0 + 2n * DAY, signAs(BUYER, d4), signAs(WORKER, d4), T0 + DAY + 2n), "OTHER_ARTIFACT");
  const d4v2 = w.escrow.settleDigest(id4, "v2", 5000n, T0 + 2n * DAY);
  reverts(() => w.escrow.settle(STRANGER, id4, "v2", 5000n, T0 + 2n * DAY, signAs(BUYER, d4v2), signAs(WORKER, d4v2), T0 + 2n * DAY + 1n), "TOO_LATE");
});

test("ATTACK front running: a delivery swapped before the accept, a stranger using a seen signature, a late dispute before the poke", () => {
  const w = world(), id = w.fund();
  w.escrow.submit(WORKER, id, "good", T0 + DAY);
  w.escrow.submit(WORKER, id, "empty", T0 + DAY + 1n); // the worker sees the accept coming and swaps the delivery first
  reverts(() => w.escrow.accept(BUYER, id, "good"), "OTHER_ARTIFACT");
  assert.deepEqual([w.escrow.stateOf(id), w.token.balanceOf(WORKER)], [STATE.SUBMITTED, 0n]);
  w.escrow.dispute(BUYER, id, T0 + 4n * DAY + 1n); // and the swap restarted the buyer's review window, so the buyer can still dispute
  const t2 = w.terms({ salt: 2n }), sig2 = signAs(WORKER, w.escrow.dealId(t2));
  w.token.mint(STRANGER, 1_000_000n); w.token.approve(STRANGER, HERE, 1_000_000n);
  reverts(() => w.escrow.fund(STRANGER, t2, sig2, T0), "NOT_BUYER"); // a seen signature funds nothing for anyone but the named buyer
  const id3 = w.fund(w.terms({ salt: 3n }));
  w.escrow.submit(WORKER, id3, "a", T0 + DAY);
  reverts(() => w.escrow.dispute(BUYER, id3, T0 + 4n * DAY + 1n), "TOO_LATE"); // a buyer who waited out the window cannot jump ahead of the poke with a dispute
});

test("ATTACK fee and rounding: the fee never exceeds its share, never comes from a refund, and no unit is lost or made, for every split of small amounts", () => {
  for (const amount of [1n, 2n, 3n, 7n, 49n, 50n, 51n, 99n, 101n, 9_999n, 10_001n]) for (const feeBps of [0n, 1n, 199n, 500n]) for (const bps of [0n, 1n, 3333n, 4999n, 5000n, 9999n, 10000n]) {
    const w = world(), id = w.fund(w.terms({ amount, feeBps }));
    const d = w.escrow.settleDigest(id, null, bps, T0 + DAY); w.escrow.settle(STRANGER, id, null, bps, T0 + DAY, signAs(BUYER, d), signAs(WORKER, d), T0);
    const [worker, fee, here] = w.bal(WORKER, PLATFORM, HERE), back = w.token.balanceOf(BUYER) - (1_000_000n - amount), part = worker + fee;
    assert.equal(worker + fee + back, amount); assert.equal(here, 0n);
    assert.ok(fee * BPS <= part * feeBps && part * BPS <= amount * bps, `fee ${fee} of ${part}, part of ${amount} at ${bps}`);
    if (bps === 0n) assert.deepEqual([worker, fee], [0n, 0n]);
  }
});

test("ATTACK a token that lies: one that keeps a part, one that says yes and moves nothing, one that refuses a party", () => {
  const keeps = world(); keeps.token.keepBps = 100n;
  reverts(() => keeps.fund(), "AMOUNT_NOT_RECEIVED");
  assert.deepEqual([keeps.escrow.deals.size, ...keeps.bal(BUYER, HERE)], [0, 1_000_000n, 0n], "the failed funding left nothing behind");
  const liar = world(); liar.token.sayYesMoveNothing = true;
  reverts(() => liar.fund(), "AMOUNT_NOT_RECEIVED");
  // The token refuses to pay the worker (a frozen address): the deal still closes, the buyer side and the fee are paid, the worker's part waits as the worker's own credit.
  const w = world(), id = w.fund(), d = w.escrow.settleDigest(id, null, 5000n, T0 + DAY);
  w.token.frozen.add(WORKER);
  w.escrow.settle(STRANGER, id, null, 5000n, T0 + DAY, signAs(BUYER, d), signAs(WORKER, d), T0);
  assert.deepEqual([w.escrow.stateOf(id), w.escrow.creditOf(WORKER), ...w.bal(WORKER, PLATFORM, BUYER, HERE)], [STATE.CLOSED, 49_000n, 0n, 1_000n, 950_000n, 49_000n]);
  reverts(() => w.escrow.withdraw(WORKER), "TRANSFER_FAILED");
  for (const thief of [BUYER, PLATFORM, STRANGER, ARBITER]) reverts(() => w.escrow.withdraw(thief), "NO_CREDIT");
  assert.equal(w.escrow.creditOf(WORKER), 49_000n);
  w.token.frozen.delete(WORKER); w.escrow.withdraw(WORKER);
  assert.deepEqual([w.escrow.creditOf(WORKER), ...w.bal(WORKER, HERE)], [0n, 49_000n, 0n]);
  reverts(() => w.escrow.withdraw(WORKER), "NO_CREDIT");
});
