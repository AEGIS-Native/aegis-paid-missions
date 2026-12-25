// The mock for the screens: plain JSON, the notice in every answer, and every forecast a screen shows ("if nobody acts, at T this happens and pays X") equal to what then happens.
import test from "node:test";
import assert from "node:assert/strict";
import { createMockEscrow, MOCK_NOTICE } from "../mock/escrow-mock.mjs";

const DAY = 86400, T0 = 1_800_000_000;
const terms = (over = {}) => ({ buyer: "buyer-1", worker: "worker-1", amount: 100000, feeBps: 200, termsHash: "terms-1", fundBy: T0 + DAY, submitBy: T0 + 10 * DAY, reviewWindow: 3 * DAY, arbiter: "arbiter-1",
  arbiterWindow: 7 * DAY, fallbackBps: 5000, salt: 1, ...over });
const calls = (r) => r.deal.actions.map((a) => a.call + ":" + a.by);

test("a screen can walk the happy path on the mock; every answer is plain JSON with the notice; the offered acts change with the state", () => {
  const m = createMockEscrow(), t = terms(), funded = m.fund("buyer-1", t, m.signTerms("worker-1", t)), id = funded.deal.id;
  assert.deepEqual([funded.ok, funded.notice, funded.deal.state, funded.deal.amount], [true, MOCK_NOTICE, "Funded", "100000"]);
  assert.deepEqual(calls(funded), ["submit:worker", "release:worker", "settle:buyer+worker"]);
  assert.deepEqual(funded.deal.clock, { ends: String(T0 + 10 * DAY), then: "no-delivery", split: { toWorker: "0", fee: "0", toBuyer: "100000" }, due: false });
  const submitted = m.submit("worker-1", id, "art-1");
  assert.deepEqual(calls(submitted), ["dispute:buyer", "accept:buyer", "release:worker", "settle:buyer+worker", "submit:worker"]);
  assert.deepEqual(submitted.deal.clock.split, null);
  const paid = m.accept("buyer-1", id, "art-1");
  assert.deepEqual([paid.deal.state, paid.deal.actions, paid.deal.closed], ["Closed", [], { why: "accept", toWorker: "98000", fee: "2000", toBuyer: "0" }]);
  assert.deepEqual([m.account("worker-1").test_units, m.account("buyer-1").test_units, m.account(m.feeRecipient).test_units], ["1098000", "900000", "2000"]);
  assert.equal(JSON.stringify([funded, submitted, paid, m.events()]).includes("[object"), false);
  assert.deepEqual(m.accept("buyer-1", id, "art-1"), { ok: false, notice: MOCK_NOTICE, now: String(T0), code: "NOT_OPEN" });
  assert.equal(/\$|USD|USDC|price|worth/i.test(JSON.stringify([funded, paid, m.account("buyer-1")])), false, "nothing in an answer reads as money");
});

test("every forecast the mock gives is what then happens: each clock, the poke it offers, and the split it promised", () => {
  const paths = [
    ["no delivery", (m, id) => {}],
    ["buyer silent (no arbiter)", (m, id) => { m.submit("worker-1", id, "a"); }, { arbiter: null, arbiterWindow: 0 }],
    ["arbiter silent", (m, id) => { m.submit("worker-1", id, "a"); m.dispute("buyer-1", id); }],
  ];
  for (const [name, reach, over = {}] of paths) for (const fallbackBps of [5000, 1234, 0]) {
    const m = createMockEscrow(), t = terms({ fallbackBps, amount: 99999, ...over }), id = m.fund("buyer-1", t, m.signTerms("worker-1", t)).deal.id;
    reach(m, id);
    const before = m.deal(id).deal, at = Number(before.clock.ends);
    assert.equal(before.clock.due, false, name);
    m.advance(at - Number(m.now()));
    assert.deepEqual([m.deal(id).deal.clock.due, m.poke("anyone", id).code], [false, "NOT_DUE"], name + ": on the clock's last second nothing is due");
    m.advance(1);
    const due = m.deal(id).deal;
    assert.deepEqual([due.clock.due, due.actions[0]], [true, { call: "poke", by: "anyone", split: before.clock.split }], name);
    const closed = m.poke("a-stranger", id).deal.closed;
    assert.deepEqual(closed, { why: before.clock.then, ...before.clock.split }, name + ": the promised split is the paid split");
  }
});

test("a refused call is an answer with a code, not a crash; a frozen account shows as a credit the screen can explain", () => {
  const m = createMockEscrow(), t = terms(), id = m.fund("buyer-1", t, m.signTerms("worker-1", t)).deal.id;
  assert.deepEqual([m.submit("buyer-1", id, "a").code, m.accept("buyer-1", id, "a").code, m.fund("buyer-1", t, m.signTerms("worker-1", t)).code, m.fund("buyer-1", terms({ salt: 2, feeBps: 501 }), null).code, m.deal("nothing").deal.state],
    ["NOT_WORKER", "BAD_STATE", "EXISTS", "BAD_TERMS", "None"]);
  m.submit("worker-1", id, "a"); m.refusePaymentsTo("worker-1");
  m.accept("buyer-1", id, "a");
  assert.deepEqual([m.account("worker-1").credit, m.withdraw("worker-1").code], ["98000", "TRANSFER_FAILED"]);
  m.refusePaymentsTo("worker-1", false);
  assert.deepEqual([m.withdraw("worker-1").ok, m.account("worker-1").credit, m.account("worker-1").test_units], [true, "0", "1098000"]);
  const d = m.fund("buyer-1", terms({ salt: 3 }), m.signTerms("worker-1", terms({ salt: 3 }))).deal.id;
  const deadline = Number(m.now()) + DAY;
  m.submit("worker-1", d, "art-v1");
  const bs = m.signSettle("buyer-1", d, "art-v1", 2500, deadline), ws = m.signSettle("worker-1", d, "art-v1", 2500, deadline);
  assert.equal(m.settle("anyone", d, "art-other", 2500, deadline, bs, ws).code, "OTHER_ARTIFACT");
  m.advance(DAY + 1);
  assert.equal(m.settle("anyone", d, "art-v1", 2500, deadline, bs, ws).code, "TOO_LATE");
  const deadline2 = Number(m.now()) + DAY;
  assert.equal(m.settle("anyone", d, "art-v1", 2500, deadline2, m.signSettle("buyer-1", d, "art-v1", 2500, deadline2), m.signSettle("worker-1", d, "art-v1", 2500, deadline2)).deal.closed.toBuyer, "75000");
});
