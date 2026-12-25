// What a screen needs to say about one deal at one moment, read from the model's public state only: the state, who may do what now,
// which clock runs and what it does when it ends, and the exact split of every exit. No rule lives here; a test compares every forecast with what the model then pays.
import { BPS, NO_ARBITER, STATE } from "./escrow-model.mjs";

export const splitOf = (deal, workerBps) => { const part = (deal.amount * workerBps) / BPS, fee = (part * deal.feeBps) / BPS; return { toWorker: part - fee, fee, toBuyer: deal.amount - part }; };

export function describeDeal(escrow, id, now) {
  const d = escrow.deals.get(id);
  if (!d) return { id, state: STATE.NONE, actions: [], clock: null };
  if (d.state === STATE.CLOSED) { const e = escrow.events.find((x) => x.kind === "Closed" && x.id === id); return { id, state: d.state, actions: [], clock: null, closed: { why: e.why, toWorker: e.toWorker, fee: e.fee, toBuyer: e.toBuyer } }; }
  const base = { id, state: d.state, buyer: d.buyer, worker: d.worker, arbiter: d.arbiter === NO_ARBITER ? null : d.arbiter, amount: d.amount, feeBps: d.feeBps, artifactHash: d.artifactHash };
  const actions = [{ call: "release", by: "worker", split: splitOf(d, 0n) }, { call: "settle", by: "buyer+worker", needs: "both signatures on one split" }];
  let clock;
  if (d.state === STATE.FUNDED) {
    clock = { ends: d.submitBy, then: "no-delivery", split: splitOf(d, 0n) };
    if (now <= d.submitBy) actions.unshift({ call: "submit", by: "worker", until: d.submitBy });
  } else if (d.state === STATE.SUBMITTED) {
    const ends = d.submittedAt + d.reviewWindow;
    clock = d.arbiter === NO_ARBITER ? { ends, then: "buyer-silent-fallback", split: splitOf(d, d.fallbackBps) } : { ends, then: "escalate", split: null };
    actions.unshift({ call: "accept", by: "buyer", artifactHash: d.artifactHash, split: splitOf(d, BPS) });
    if (now <= ends) actions.unshift({ call: "dispute", by: "buyer", until: ends, ...(d.arbiter === NO_ARBITER ? { split: splitOf(d, d.fallbackBps) } : {}) });
    if (now <= d.submitBy) actions.push({ call: "submit", by: "worker", until: d.submitBy, note: "replaces the delivery and restarts the review window" });
  } else {
    const ends = d.disputedAt + d.arbiterWindow;
    clock = { ends, then: "arbiter-silent", split: splitOf(d, d.fallbackBps) };
    actions.unshift({ call: "accept", by: "buyer", artifactHash: d.artifactHash, split: splitOf(d, BPS) });
    if (now <= ends) actions.unshift({ call: "resolve", by: "arbiter", until: ends, needs: "a split between buyer and worker" });
  }
  if (now > clock.ends) actions.unshift({ call: "poke", by: "anyone", split: clock.split });
  return { ...base, actions, clock: { ...clock, due: now > clock.ends } };
}
