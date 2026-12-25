// Random call sequences against the model, checked two ways (ESCROW_V1_ONE_PAGE.md, target numbers):
//  (a) the six invariants on what the model shows from outside, after EVERY call;
//  (b) a second, separately written reading of the rules (the SHADOW below: a flat table, no shared code with the model) that says before each call whether it
//      must succeed and where every unit must be afterwards. Model and shadow must agree on every call.
// Run: node tests/fuzz.mjs <sequences> <first seed>. A break prints the seed and the calls of that sequence, and exits 1. The same seed gives the same sequence.
import { BPS, Escrow, MAX_WINDOW, NO_ARBITER, Revert, STATE, TestToken, signAs } from "../model/escrow-model.mjs";

const SEQUENCES = Number(process.argv[2] ?? 2000), FIRST = Number(process.argv[3] ?? 1), MODEL = process.env.ESCROW_MODEL; // ESCROW_MODEL: a broken copy of the model, to prove this harness can fail
const model = MODEL ? await import(MODEL) : null, EscrowUnderTest = model?.Escrow ?? Escrow;
const DAY = 86400n, T0 = 1_800_000_000n, HERE = "0xESCROW", PLATFORM = "0xFEE", STRANGER = "0xS", ATTACKER = "0xX", CAP = 500n;
const BUYERS = ["0xB1", "0xB2", "0xB3"], WORKERS = ["0xW1", "0xW2", "0xW3"], ARBITERS = ["0xA1", "0xA2"], EVERYONE = [...BUYERS, ...WORKERS, ...ARBITERS, STRANGER, ATTACKER, PLATFORM];
const START = 10n ** 15n;
function rng(seed) { let a = seed >>> 0; return () => { a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

function sequence(seed, stats) {
  const r = rng(seed), int = (n) => Math.floor(r() * n), pick = (list) => list[int(list.length)], big = (n) => BigInt(int(n)), chance = (p) => r() < p;
  const token = new TestToken(), escrow = new EscrowUnderTest({ token, feeRecipient: PLATFORM, feeCapBps: CAP, chainId: 31337, address: HERE });
  for (const a of EVERYONE) { token.mint(a, START); token.approve(a, HERE, START * 10n); }
  // ---- the shadow: what the rules say, written flat ----
  const deals = new Map(), balance = new Map(EVERYONE.map((a) => [a, START])), credit = new Map(), frozen = token.frozen, log = [];
  balance.set(HERE, 0n);
  let now = T0, fees = 0n, salt = 0n;
  const blocked = (a) => frozen.has(a) || frozen.has(HERE);
  const pay = (to, amount) => { if (amount === 0n) return; if (blocked(to)) credit.set(to, (credit.get(to) ?? 0n) + amount); else { balance.set(to, balance.get(to) + amount); balance.set(HERE, balance.get(HERE) - amount); } };
  const close = (d, bps) => { const part = (d.t.amount * bps) / BPS, fee = (part * d.t.feeBps) / BPS; d.state = "Closed"; d.closes++; fees += fee; pay(d.t.worker, part - fee); pay(PLATFORM, fee); pay(d.t.buyer, d.t.amount - part);
    if (fee * BPS > part * CAP || (part === 0n && fee !== 0n)) fail("fee over its ceiling or taken from nothing"); };
  const due = (d) => (d.state === "Funded" && now > d.t.submitBy ? { act: "close", bps: 0n } : d.state === "Submitted" && now > d.submittedAt + d.t.reviewWindow ? (d.t.arbiter !== NO_ARBITER ? { act: "escalate" } : { act: "close", bps: d.t.fallbackBps }) : d.state === "Disputed" && now > d.disputedAt + d.t.arbiterWindow ? { act: "close", bps: d.t.fallbackBps } : null);
  const isOpen = (d) => d !== undefined && d.state !== "Closed";
  const fail = (what) => { const e = new Error(`BREAK seed=${seed} step=${log.length}: ${what}\n` + log.slice(-12).join("\n")); e.fuzz = true; throw e; };

  // ---- what must hold after every call, read from the model's outside only ----
  function check(what) {
    let open = 0n, credits = 0n;
    for (const [id, d] of deals) { if (escrow.stateOf(id) !== d.state) fail(`${what}: state ${escrow.stateOf(id)}, rules say ${d.state}`); if (d.state !== "Closed") open += d.t.amount; if (d.closes > 1) fail("a deal paid out twice"); }
    for (const a of EVERYONE) { const c = escrow.creditOf(a); credits += c; if (c !== (credit.get(a) ?? 0n)) fail(`${what}: credit of ${a} is ${c}, rules say ${credit.get(a) ?? 0n}`);
      if (token.balanceOf(a) !== balance.get(a)) fail(`${what}: balance of ${a} is ${token.balanceOf(a)}, rules say ${balance.get(a)}`); }
    if (token.balanceOf(HERE) !== open + credits) fail(`${what}: the escrow holds ${token.balanceOf(HERE)}, open deals + credits are ${open + credits}`); // invariant 3
    for (const a of [...ARBITERS, STRANGER, ATTACKER]) if (token.balanceOf(a) + escrow.creditOf(a) !== START) fail(`${what}: ${a}, who is party to nothing, gained or lost`); // invariant 5
    if (token.balanceOf(PLATFORM) + escrow.creditOf(PLATFORM) !== START + fees) fail(`${what}: the fee recipient holds something other than fees`); // invariants 5, 6
    let total = 0n; for (const a of [...EVERYONE, HERE]) total += token.balanceOf(a); if (total !== START * BigInt(EVERYONE.length)) fail("units were made or lost"); // invariants 1, 2
  }
  /** One call: the shadow says `must`, the model is called, both must agree; `then` moves the shadow. A refused call must leave the model untouched (check() compares everything). */
  function call(name, must, run, then) {
    log.push(`${now - T0}s ${name} expect=${must ? "ok" : "refuse"}`);
    let ok = true; try { run(); } catch (e) { if (!(e instanceof Revert) && e?.constructor?.name !== "Revert") throw e; ok = false; log[log.length - 1] += " got=" + e.code; }
    if (ok !== must) fail(`${name}: the model ${ok ? "accepted" : "refused"} what the rules ${must ? "allow" : "forbid"}`);
    if (ok) { then?.(); stats.ok++; } else stats.refused++;
    check(name);
  }
  const who = (right) => (chance(0.75) ? right : pick(EVERYONE)), anyDeal = () => { const open = [...deals].filter(([, d]) => d.state !== "Closed").map(([id]) => id); return open.length && chance(0.85) ? pick(open) : deals.size ? pick([...deals.keys()]) : "no-deal"; }, bps = () => (chance(0.3) ? pick([0n, BPS, 5000n]) : chance(0.05) ? BPS + 1n + big(5) : big(10001));
  const acts = {
    fund() {
      const t = { buyer: pick(BUYERS), worker: pick(WORKERS), amount: chance(0.4) ? 1n + big(200) : 1n + big(1e9) * 1000n, feeBps: big(Number(CAP) + 1), termsHash: "h" + int(4), fundBy: now + big(2 * 86400),
        submitBy: 0n, reviewWindow: 1n + big(5 * 86400), arbiter: chance(0.3) ? NO_ARBITER : pick(ARBITERS), arbiterWindow: 0n, fallbackBps: bps(), salt: salt++ };
      t.submitBy = t.fundBy + 1n + big(10 * 86400); t.arbiterWindow = t.arbiter === NO_ARBITER ? 0n : 1n + big(5 * 86400);
      const twist = chance(0.2) ? pick(["feeBps", "amount", "self", "arbiter", "late", "window", "noArbiterWindow", "longReview"]) : null;
      if (twist === "feeBps") t.feeBps = CAP + 1n; if (twist === "amount") t.amount = 0n; if (twist === "self") t.worker = t.buyer; if (twist === "arbiter") t.arbiter = pick([PLATFORM, t.buyer, t.worker]);
      if (twist === "late") t.fundBy = now - 1n; if (twist === "window") t.reviewWindow = 0n; if (twist === "noArbiterWindow") t.arbiterWindow = t.arbiter === NO_ARBITER ? 5n : 0n; if (twist === "longReview") t.reviewWindow = MAX_WINDOW + 1n;
      const reuse = chance(0.08) && deals.size ? deals.get(anyDeal()).t : null, terms = reuse ?? t, id = escrow.dealId(terms), caller = who(terms.buyer);
      const sig = chance(0.1) ? pick([signAs(ATTACKER, id), signAs(terms.buyer, id), signAs(terms.worker, id + "x"), null]) : signAs(terms.worker, id);
      const valid = terms.amount > 0n && terms.feeBps <= CAP && terms.fallbackBps < BPS && terms.buyer !== terms.worker && ![terms.buyer, terms.worker, PLATFORM].includes(terms.arbiter) &&
        now <= terms.fundBy && terms.fundBy < terms.submitBy && terms.submitBy <= now + MAX_WINDOW && terms.reviewWindow > 0n && terms.reviewWindow <= MAX_WINDOW && (terms.arbiter === NO_ARBITER ? terms.arbiterWindow === 0n : terms.arbiterWindow > 0n);
      const must = valid && caller === terms.buyer && !deals.has(id) && sig?.signer === terms.worker && sig?.digest === id && !blocked(terms.buyer) && balance.get(terms.buyer) >= terms.amount;
      call(`fund by ${caller} amount=${terms.amount} twist=${twist}`, must, () => escrow.fund(caller, terms, sig, now), () => { deals.set(id, { t: terms, state: "Funded", hash: null, submittedAt: null, disputedAt: null, closes: 0 });
        balance.set(terms.buyer, balance.get(terms.buyer) - terms.amount); balance.set(HERE, balance.get(HERE) + terms.amount); });
    },
    submit() { const id = anyDeal(), d = deals.get(id), caller = who(d?.t.worker), hash = chance(0.05) ? "" : "art" + int(3);
      call(`submit by ${caller}`, isOpen(d) && (d.state === "Funded" || d.state === "Submitted") && caller === d.t.worker && now <= d.t.submitBy && hash !== "", () => escrow.submit(caller, id, hash, now), () => Object.assign(d, { state: "Submitted", hash, submittedAt: now })); },
    accept() { const id = anyDeal(), d = deals.get(id), caller = who(d?.t.buyer), hash = chance(0.8) ? d?.hash : "art" + int(3);
      call(`accept by ${caller}`, isOpen(d) && (d.state === "Submitted" || d.state === "Disputed") && caller === d.t.buyer && hash === d.hash, () => escrow.accept(caller, id, hash), () => close(d, BPS)); },
    dispute() { const id = anyDeal(), d = deals.get(id), caller = who(d?.t.buyer);
      call(`dispute by ${caller}`, isOpen(d) && d.state === "Submitted" && caller === d.t.buyer && now <= d.submittedAt + d.t.reviewWindow, () => escrow.dispute(caller, id, now), () => { if (d.t.arbiter === NO_ARBITER) close(d, d.t.fallbackBps); else Object.assign(d, { state: "Disputed", disputedAt: now }); }); },
    resolve() { const id = anyDeal(), d = deals.get(id), caller = who(d?.t.arbiter), split = bps();
      call(`resolve by ${caller} bps=${split}`, isOpen(d) && d.state === "Disputed" && caller === d.t.arbiter && now <= d.disputedAt + d.t.arbiterWindow && split <= BPS, () => escrow.resolve(caller, id, split, now), () => close(d, split)); },
    release() { const id = anyDeal(), d = deals.get(id), caller = who(d?.t.worker);
      call(`release by ${caller}`, isOpen(d) && caller === d.t.worker, () => escrow.release(caller, id), () => close(d, 0n)); },
    settle() { const id = anyDeal(), d = deals.get(id), art = d?.hash ?? null, dl = now + 86400n, split = bps(), digest = escrow.settleDigest(id, art, split, dl), other = escrow.settleDigest(id, art, (split + 1n) % BPS, dl), forged = chance(0.3) ? int(5) : -1;
      const sigB = forged === -1 || forged === 4 ? signAs(d?.t.buyer, digest) : [signAs(ATTACKER, digest), signAs(d?.t.worker, digest), signAs(d?.t.buyer, other), null][forged];
      const sigW = forged === 4 ? signAs(d?.t.buyer, digest) : signAs(d?.t.worker, digest), caller = pick(EVERYONE);
      call(`settle by ${caller} bps=${split} forged=${forged}`, isOpen(d) && split <= BPS && forged === -1, () => escrow.settle(caller, id, art, split, dl, sigB, sigW, now), () => close(d, split)); },
    poke() { const id = anyDeal(), d = deals.get(id), caller = pick(EVERYONE), nxt = isOpen(d) ? due(d) : null;
      call(`poke by ${caller}`, nxt !== null, () => escrow.poke(caller, id, now), () => { if (nxt.act === "escalate") Object.assign(d, { state: "Disputed", disputedAt: now }); else close(d, nxt.bps); }); },
    withdraw() { const caller = chance(0.6) && credit.size ? pick([...credit.keys()]) : pick(EVERYONE), owed = credit.get(caller) ?? 0n;
      call(`withdraw by ${caller}`, owed > 0n && !blocked(caller), () => escrow.withdraw(caller), () => { credit.set(caller, 0n); balance.set(caller, balance.get(caller) + owed); balance.set(HERE, balance.get(HERE) - owed); }); },
    // Half of the time steps land exactly ON a clock's last second or one second past it: the rules turn there, and a mistake of one second is found only there.
    time() { const edges = []; for (const d of deals.values()) if (d.state !== "Closed") for (const e of [d.t.fundBy, d.t.submitBy, d.submittedAt === null ? null : d.submittedAt + d.t.reviewWindow, d.disputedAt === null ? null : d.disputedAt + d.t.arbiterWindow])
        if (e !== null) for (const at of [e, e + 1n]) if (at >= now) edges.push(at);
      now = edges.length && chance(0.5) ? pick(edges) : now + pick([1n, 3600n, DAY, 3n * DAY, 12n * DAY, big(86400) + 1n]); log.push(`time -> ${now - T0}s`); },
    freeze() { const a = chance(0.1) ? HERE : pick(EVERYONE); if (frozen.has(a)) frozen.delete(a); else if (frozen.size < 3) frozen.add(a); log.push(`token ${frozen.has(a) ? "refuses" : "pays again"} ${a}`); },
  };
  const menu = [["fund", 12], ["submit", 14], ["accept", 9], ["dispute", 8], ["resolve", 8], ["release", 2], ["settle", 4], ["poke", 14], ["withdraw", 6], ["time", 17], ["freeze", 4]], weight = menu.reduce((n, [, w]) => n + w, 0);
  acts.fund();
  for (let step = 0, steps = 20 + int(25); step < steps; step++) { let x = r() * weight; for (const [name, w] of menu) { if ((x -= w) < 0) { acts[name](); break; } } }
  // Invariant 4: no deal waits for anybody. With enough time, ONE poke by a stranger ends every open deal; then every credit can be taken out and the escrow is empty.
  now += 2n * MAX_WINDOW;
  for (const [id, d] of deals) if (d.state !== "Closed") call("final poke", true, () => escrow.poke(STRANGER, id, now), () => close(d, due(d)));
  frozen.clear();
  for (const [a, owed] of credit) if (owed > 0n) call("final withdraw", true, () => escrow.withdraw(a), () => { credit.set(a, 0n); balance.set(a, balance.get(a) + owed); balance.set(HERE, balance.get(HERE) - owed); });
  if (token.balanceOf(HERE) !== 0n) fail("money is left in the escrow after every deal ended and every credit was taken");
  stats.deals += deals.size;
  for (const e of escrow.events) if (e.kind === "Closed") { stats.exits[e.why] = (stats.exits[e.why] ?? 0) + 1; if (e.toWorker > 0n && e.toBuyer > 0n) stats.splits++; }
  stats.credits += [...credit.keys()].length;
}

const stats = { ok: 0, refused: 0, deals: 0, exits: {}, splits: 0, credits: 0 }, started = Date.now();
try { for (let i = 0; i < SEQUENCES; i++) sequence(FIRST + i, stats); }
catch (e) { if (!e.fuzz) throw e; console.log(e.message); console.log(`RESULT break after ${Date.now() - started} ms`); process.exit(1); }
console.log(`RESULT sequences=${SEQUENCES} seeds=${FIRST}..${FIRST + SEQUENCES - 1} deals=${stats.deals} calls_accepted=${stats.ok} calls_refused=${stats.refused} breaks=0 ms=${Date.now() - started} exits=${JSON.stringify(stats.exits)} split_payouts=${stats.splits} parties_with_a_credit=${stats.credits}`);
