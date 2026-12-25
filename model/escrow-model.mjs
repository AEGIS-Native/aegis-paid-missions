// Paid Missions escrow v1: the executable MODEL of the rules (ESCROW_V1_ONE_PAGE.md). Private; local only; no chain, no key, no money.
// It is the reference the contract is later compared with, call by call, and the engine behind the mock for the Hub's screens.
// Whole numbers only (BigInt). Every call either changes state completely or throws Revert and changes nothing.
export const BPS = 10000n, MAX_WINDOW = 365n * 86400n;
export const STATE = Object.freeze({ NONE: "None", FUNDED: "Funded", SUBMITTED: "Submitted", DISPUTED: "Disputed", CLOSED: "Closed" });
export class Revert extends Error { constructor(code) { super(code); this.code = code; } }
const need = (ok, code) => { if (!ok) throw new Revert(code); };
const nat = (v) => typeof v === "bigint" && v >= 0n;
export const NO_ARBITER = "0x0";
export const TERM_FIELDS = Object.freeze(["buyer", "worker", "amount", "feeBps", "termsHash", "fundBy", "submitBy", "reviewWindow", "arbiter", "arbiterWindow", "fallbackBps", "salt"]);

/** A signature in the model: who signed which digest. A real chain checks the same two facts with a curve; forging is modelled by handing in a wrong signer or digest. */
export const signAs = (signer, digest) => Object.freeze({ signer, digest });
const signed = (sig, signer, digest) => sig !== null && typeof sig === "object" && sig.signer === signer && sig.digest === digest;

export class Escrow {
  /** token: { balanceOf(a), transfer(from,to,amount) -> bool, transferFrom(spender,from,to,amount) -> bool }. The three constants never change. */
  constructor({ token, feeRecipient, feeCapBps, chainId, address }) {
    need(nat(feeCapBps) && feeCapBps <= BPS, "BAD_CAP");
    Object.assign(this, { token, feeRecipient, feeCapBps, chainId, address });
    this.deals = new Map(); this.credits = new Map(); this.locked = false; this.events = [];
    Object.freeze(this.domain = `escrow-v1|${chainId}|${address}`);
  }
  /** The deal id: the terms and the domain (chain and contract), so terms signed for another chain or contract are another id. The model keeps the text itself, a contract its hash. */
  dealId(terms) { return this.domain + "|deal|" + TERM_FIELDS.map((k) => String(terms?.[k])).join("|"); }
  settleDigest(id, artifactHash, workerBps, deadline) { return this.domain + "|settle|" + id + "|" + String(artifactHash ?? "") + "|" + String(workerBps) + "|" + String(deadline); }
  stateOf(id) { return this.deals.get(id)?.state ?? STATE.NONE; }
  creditOf(who) { return this.credits.get(who) ?? 0n; }

  #enter() { need(!this.locked, "REENTERED"); this.locked = true; }
  #open(id) { const d = this.deals.get(id); need(d && d.state !== STATE.CLOSED, "NOT_OPEN"); return d; }
  /** The one place money leaves a deal. State first, payments after; a refused payment becomes that party's credit, so one frozen side cannot hold the other's money. */
  #close(id, d, workerBps, why) {
    const workerPart = (d.amount * workerBps) / BPS, fee = (workerPart * d.feeBps) / BPS, toWorker = workerPart - fee, toBuyer = d.amount - workerPart;
    d.state = STATE.CLOSED;
    this.events.push({ kind: "Closed", id, why, toWorker, fee, toBuyer });
    for (const [to, amount] of [[d.worker, toWorker], [this.feeRecipient, fee], [d.buyer, toBuyer]]) {
      if (amount === 0n) continue;
      if (!this.token.transfer(this.address, to, amount)) this.credits.set(to, this.creditOf(to) + amount);
    }
  }
  /** One call: no second call may start inside it, and a call that fails leaves nothing behind, in this model as on a chain (escrow state AND token state go back). */
  #guard(run) {
    this.#enter();
    const deals = new Map([...this.deals].map(([k, v]) => [k, { ...v }])), credits = new Map(this.credits), events = this.events.length, token = this.token.snapshot?.();
    try { return run(); }
    catch (error) { this.deals = deals; this.credits = credits; this.events.length = events; if (token !== undefined) this.token.restore(token); throw error; }
    finally { this.locked = false; }
  }

  fund(caller, terms, workerSig, now) { return this.#guard(() => {
    const t = terms ?? {};
    need(TERM_FIELDS.every((k) => t[k] !== undefined) && Object.keys(t).length === TERM_FIELDS.length, "BAD_TERMS");
    need(caller === t.buyer, "NOT_BUYER");
    need([t.amount, t.feeBps, t.fundBy, t.submitBy, t.reviewWindow, t.arbiterWindow, t.fallbackBps].every(nat), "BAD_TERMS");
    need(t.amount > 0n && t.feeBps <= this.feeCapBps && t.fallbackBps < BPS, "BAD_TERMS");
    need(t.buyer !== t.worker && ![t.buyer, t.worker].includes(this.feeRecipient) && ![t.buyer, t.worker].includes(this.address) && ![t.buyer, t.worker].includes(NO_ARBITER), "BAD_PARTY");
    need(![t.buyer, t.worker, this.feeRecipient, this.address].includes(t.arbiter), "BAD_ARBITER");
    need(now <= t.fundBy && t.fundBy < t.submitBy && t.submitBy <= now + MAX_WINDOW, "BAD_TIME");
    need(t.reviewWindow > 0n && t.reviewWindow <= MAX_WINDOW && t.arbiterWindow <= MAX_WINDOW && (t.arbiter === NO_ARBITER ? t.arbiterWindow === 0n : t.arbiterWindow > 0n), "BAD_TIME");
    const id = this.dealId(t);
    need(!this.deals.has(id), "EXISTS");
    need(signed(workerSig, t.worker, id), "BAD_SIGNATURE");
    const before = this.token.balanceOf(this.address);
    need(this.token.transferFrom(this.address, t.buyer, this.address, t.amount) === true, "TRANSFER_FAILED");
    need(this.token.balanceOf(this.address) - before === t.amount, "AMOUNT_NOT_RECEIVED"); // a token that keeps a part, or pays nothing and says yes
    this.deals.set(id, { state: STATE.FUNDED, buyer: t.buyer, worker: t.worker, amount: t.amount, feeBps: t.feeBps, submitBy: t.submitBy, reviewWindow: t.reviewWindow,
      arbiter: t.arbiter, arbiterWindow: t.arbiterWindow, fallbackBps: t.fallbackBps, artifactHash: null, submittedAt: null, disputedAt: null });
    this.events.push({ kind: "Funded", id });
    return id;
  }); }
  submit(caller, id, artifactHash, now) { return this.#guard(() => {
    const d = this.#open(id);
    need(caller === d.worker, "NOT_WORKER");
    need(d.state === STATE.FUNDED || d.state === STATE.SUBMITTED, "BAD_STATE");
    need(now <= d.submitBy, "TOO_LATE");
    need(typeof artifactHash === "string" && artifactHash.length > 0, "BAD_HASH");
    Object.assign(d, { state: STATE.SUBMITTED, artifactHash, submittedAt: now });
    this.events.push({ kind: "Submitted", id, artifactHash });
  }); }
  accept(caller, id, artifactHash) { return this.#guard(() => {
    const d = this.#open(id);
    need(caller === d.buyer, "NOT_BUYER");
    need(d.state === STATE.SUBMITTED || d.state === STATE.DISPUTED, "BAD_STATE");
    need(artifactHash === d.artifactHash, "OTHER_ARTIFACT"); // the buyer pays for the delivery the buyer saw, not for one swapped in just before
    this.#close(id, d, BPS, "accept");
  }); }
  dispute(caller, id, now) { return this.#guard(() => {
    const d = this.#open(id);
    need(caller === d.buyer, "NOT_BUYER");
    need(d.state === STATE.SUBMITTED, "BAD_STATE");
    need(now <= d.submittedAt + d.reviewWindow, "TOO_LATE");
    if (d.arbiter === NO_ARBITER) return this.#close(id, d, d.fallbackBps, "dispute-no-arbiter");
    Object.assign(d, { state: STATE.DISPUTED, disputedAt: now });
    this.events.push({ kind: "Disputed", id });
  }); }
  resolve(caller, id, workerBps, now) { return this.#guard(() => {
    const d = this.#open(id);
    need(d.state === STATE.DISPUTED, "BAD_STATE");
    need(caller === d.arbiter, "NOT_ARBITER");
    need(now <= d.disputedAt + d.arbiterWindow, "TOO_LATE");
    need(nat(workerBps) && workerBps <= BPS, "BAD_SPLIT");
    this.#close(id, d, workerBps, "resolve");
  }); }
  release(caller, id) { return this.#guard(() => {
    const d = this.#open(id);
    need(caller === d.worker, "NOT_WORKER");
    this.#close(id, d, 0n, "release");
  }); }
  /** Both parties signed this split of this deal's current submission before `deadline`. Anyone may bring the two signatures. */
  settle(_caller, id, artifactHash, workerBps, deadline, buyerSig, workerSig, now) { return this.#guard(() => {
    const d = this.#open(id);
    need(nat(deadline) && nat(now) && now <= deadline, "TOO_LATE");
    need((artifactHash ?? null) === d.artifactHash, "OTHER_ARTIFACT");
    need(nat(workerBps) && workerBps <= BPS, "BAD_SPLIT");
    const digest = this.settleDigest(id, artifactHash ?? null, workerBps, deadline);
    need(signed(buyerSig, d.buyer, digest) && signed(workerSig, d.worker, digest), "BAD_SIGNATURE");
    this.#close(id, d, workerBps, "settle");
  }); }
  /** Anyone may end a deal whose clock has run out. The caller decides nothing: the split is the one both signed. */
  poke(_caller, id, now) { return this.#guard(() => {
    const d = this.#open(id);
    if (d.state === STATE.FUNDED && now > d.submitBy) return this.#close(id, d, 0n, "no-delivery");
    if (d.state === STATE.SUBMITTED && now > d.submittedAt + d.reviewWindow) {
      if (d.arbiter !== NO_ARBITER) { d.state = STATE.DISPUTED; d.disputedAt = now; this.events.push({ kind: "Disputed", id }); return; }
      return this.#close(id, d, d.fallbackBps, "buyer-silent-fallback");
    }
    if (d.state === STATE.DISPUTED && now > d.disputedAt + d.arbiterWindow) return this.#close(id, d, d.fallbackBps, "arbiter-silent");
    throw new Revert("NOT_DUE");
  }); }
  withdraw(caller) { return this.#guard(() => {
    const amount = this.creditOf(caller);
    need(amount > 0n, "NO_CREDIT");
    this.credits.set(caller, 0n);
    need(this.token.transfer(this.address, caller, amount) === true, "TRANSFER_FAILED");
    this.events.push({ kind: "Withdrawn", who: caller, amount });
  }); }
}

/** A plain token for tests: balances, allowances, addresses it refuses to pay (frozen), and switches that make it lie. */
export class TestToken {
  constructor() { this.balances = new Map(); this.allowances = new Map(); this.frozen = new Set(); this.keepBps = 0n; this.sayYesMoveNothing = false; this.onTransfer = null; }
  balanceOf(a) { return this.balances.get(a) ?? 0n; }
  snapshot() { return { balances: new Map(this.balances), allowances: new Map(this.allowances) }; }
  restore(snap) { this.balances = new Map(snap.balances); this.allowances = new Map(snap.allowances); }
  mint(a, amount) { this.balances.set(a, this.balanceOf(a) + amount); }
  approve(owner, spender, amount) { this.allowances.set(owner + ">" + spender, amount); }
  #move(from, to, amount) {
    if (this.frozen.has(from) || this.frozen.has(to) || this.balanceOf(from) < amount) return false;
    if (this.sayYesMoveNothing) return true;
    const kept = (amount * this.keepBps) / BPS;
    this.balances.set(from, this.balanceOf(from) - amount); this.balances.set(to, this.balanceOf(to) + amount - kept);
    if (this.onTransfer) this.onTransfer(from, to, amount);
    return true;
  }
  transfer(from, to, amount) { return this.#move(from, to, amount); }
  transferFrom(spender, from, to, amount) {
    const key = from + ">" + spender, allowed = this.allowances.get(key) ?? 0n;
    if (allowed < amount) return false;
    if (!this.#move(from, to, amount)) return false;
    this.allowances.set(key, allowed - amount);
    return true;
  }
}
