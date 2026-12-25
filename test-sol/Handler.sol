// SPDX-License-Identifier: UNLICENSED
// The driver of the random sequences against the CONTRACT, and a second reading of the rules written flat (the SHADOW): before every call it says whether the
// call must succeed and where every unit must be afterwards; contract and shadow must agree on every call. It shares no code with the contract.
// Same structure as tests/fuzz.mjs on the model. LOCAL only; keys exist only inside a test run.
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {MissionEscrow} from "../contracts/MissionEscrow.sol";
import {TestToken} from "./TestToken.sol";

contract Handler is Test {
    uint256 internal constant BPS = 10_000;
    uint256 internal constant MAX_WINDOW = 365 days;
    uint256 public constant START = 1e15;
    uint16 public constant CAP = 500;
    uint256 internal constant ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    MissionEscrow public escrow; TestToken public token; address public here; address public platform;
    address[] public everyone; address[3] internal buyers; address[3] internal workers; address[2] internal arbiters; address internal stranger; address internal attacker;
    mapping(address => uint256) internal keyOf;

    struct Shadow { MissionEscrow.Terms t; uint8 state; bytes32 hash; uint64 submittedAt; uint64 disputedAt; uint8 closes; }
    bytes32[] public ids; mapping(bytes32 => Shadow) internal sh; mapping(bytes32 => bool) internal known;
    mapping(address => uint256) public bal; mapping(address => uint256) public credit; uint256 public fees; uint256 internal salt; uint256 internal frozenCount;

    string public broken; uint256 public accepted; uint256 public refused;
    mapping(bytes32 => uint256) public exits; uint256 public creditsMade;

    constructor() {
        token = new TestToken(); platform = makeAddr("fee recipient");
        escrow = new MissionEscrow(address(token), platform, CAP); here = address(escrow);
        string[10] memory names = ["b1", "b2", "b3", "w1", "w2", "w3", "a1", "a2", "stranger", "attacker"];
        for (uint256 i = 0; i < 10; i++) { (address a, uint256 k) = makeAddrAndKey(names[i]); keyOf[a] = k; everyone.push(a);
            if (i < 3) buyers[i] = a; else if (i < 6) workers[i - 3] = a; else if (i < 8) arbiters[i - 6] = a; else if (i == 8) stranger = a; else attacker = a; }
        everyone.push(platform);
        for (uint256 i = 0; i < everyone.length; i++) { token.mint(everyone[i], START); bal[everyone[i]] = START; vm.prank(everyone[i]); token.approve(here, type(uint256).max); }
    }

    // ---- small tools ----
    function _r(uint256 seed, uint256 n) private pure returns (uint256) { return uint256(keccak256(abi.encode(seed, n))); }
    function _sig(address who, bytes32 digest) private view returns (bytes memory) { (uint8 v, bytes32 r, bytes32 s) = vm.sign(keyOf[who], digest); return abi.encodePacked(r, s, v); }
    function _blocked(address a) private view returns (bool) { return token.frozen(a) || token.frozen(here); }
    function _break(string memory what) private { if (bytes(broken).length == 0) broken = what; }
    function _who(uint256 r, address right) private view returns (address) { return r % 4 != 0 ? right : everyone[(r >> 8) % everyone.length]; }
    /// Mostly a deal in a state where the act can happen (`want`: one bit per state), so the sequences go deep; sometimes any deal, so the refusals are tried too.
    function _anyDeal(uint256 r, uint256 want) private view returns (bytes32) {
        if (ids.length == 0) return keccak256("no deal");
        uint256 start = (r >> 8) % ids.length;
        if (r % 100 < 70) for (uint256 i = 0; i < ids.length; i++) { bytes32 id = ids[(start + i) % ids.length]; if ((want >> sh[id].state) & 1 == 1) return id; }
        if (r % 100 < 90) for (uint256 i = 0; i < ids.length; i++) { bytes32 id = ids[(start + i) % ids.length]; if (sh[id].state != 4) return id; }
        return ids[(r >> 16) % ids.length];
    }
    function _bps(uint256 r) private pure returns (uint16) { uint256 k = r % 100; if (k < 30) return [uint16(0), 10_000, 5000][(r >> 8) % 3]; if (k < 35) return uint16(10_001 + (r >> 8) % 5); return uint16((r >> 8) % 10_001); }
    function _open(Shadow storage s) private view returns (bool) { return s.state != 0 && s.state != 4; }

    // ---- the shadow's own rules ----
    function _pay(address to, uint256 amount) private {
        if (amount == 0) return;
        if (_blocked(to)) { credit[to] += amount; creditsMade++; } else { bal[to] += amount; bal[here] -= amount; }
    }
    function _close(Shadow storage s, uint256 bps, bytes32 why) private {
        uint256 part = (s.t.amount * bps) / BPS; uint256 fee = (part * s.t.feeBps) / BPS;
        s.state = 4; s.closes++; fees += fee; exits[why]++;
        if (fee * BPS > part * CAP || (part == 0 && fee != 0)) _break("fee over its ceiling or taken from nothing");
        _pay(s.t.worker, part - fee); _pay(platform, fee); _pay(s.t.buyer, s.t.amount - part);
    }
    function _due(Shadow storage s) private view returns (bool, uint256, bytes32) {
        if (s.state == 1 && block.timestamp > s.t.submitBy) return (true, 0, "no-delivery");
        if (s.state == 2 && block.timestamp > uint256(s.submittedAt) + s.t.reviewWindow) {
            if (s.t.arbiter != address(0)) return (true, 0, "escalate");
            return (true, s.t.fallbackBps, "buyer-silent-fallback");
        }
        if (s.state == 3 && block.timestamp > uint256(s.disputedAt) + s.t.arbiterWindow) return (true, s.t.fallbackBps, "arbiter-silent");
        return (false, 0, "");
    }
    /// One call: the shadow says `must`, the contract is called as `caller`, both must agree. Returns whether it went through.
    function _call(address caller, bytes memory data, bool must, string memory name) private returns (bool ok) {
        vm.prank(caller); (ok, ) = here.call(data);
        if (ok != must) _break(string.concat(name, ok ? ": the contract accepted what the rules forbid" : ": the contract refused what the rules allow"));
        if (ok) accepted++; else refused++;
    }
    /// After every call: every state, balance and credit of the contract equals the shadow's. A refused call must have changed nothing (the shadow did not move).
    function _check(string memory name) private {
        for (uint256 i = 0; i < ids.length; i++) { Shadow storage s = sh[ids[i]]; if (uint8(escrow.deal(ids[i]).state) != s.state) _break(string.concat(name, ": state differs")); if (s.closes > 1) _break("a deal paid out twice"); }
        for (uint256 i = 0; i < everyone.length; i++) { address a = everyone[i];
            if (token.balanceOf(a) != bal[a]) _break(string.concat(name, ": a balance differs")); if (escrow.credits(a) != credit[a]) _break(string.concat(name, ": a credit differs")); }
        if (token.balanceOf(here) != bal[here]) _break(string.concat(name, ": the escrow's balance differs"));
    }

    // ---- the calls the fuzzer chooses from ----
    function fund(uint256 seed) external { _fund(seed, false); }
    function fundPlain(uint256 seed) external { _fund(seed, true); }
    function _terms(uint256 seed) private returns (MissionEscrow.Terms memory t) {
        uint256 now_ = block.timestamp;
        t.buyer = buyers[_r(seed, 1) % 3]; t.worker = workers[_r(seed, 2) % 3];
        t.amount = _r(seed, 3) % 10 < 4 ? 1 + _r(seed, 4) % 200 : (1 + _r(seed, 4) % 1e9) * 1000;
        t.feeBps = uint16(_r(seed, 5) % (uint256(CAP) + 1)); t.termsHash = bytes32(_r(seed, 6) % 4);
        t.fundBy = uint64(now_ + _r(seed, 7) % 2 days); t.submitBy = uint64(uint256(t.fundBy) + 1 + _r(seed, 8) % 10 days);
        t.reviewWindow = uint32(1 + _r(seed, 9) % 5 days); t.fallbackBps = _bps(_r(seed, 11));
        if (_r(seed, 12) % 10 >= 3) { t.arbiter = arbiters[_r(seed, 13) % 2]; t.arbiterWindow = uint32(1 + _r(seed, 14) % 5 days); }
        t.salt = salt++;
    }
    function _twist(MissionEscrow.Terms memory t, uint256 r) private view {
        uint256 k = r % 10;
        if (k == 0) t.feeBps = CAP + 1; else if (k == 1) t.amount = 0; else if (k == 2) t.worker = t.buyer; else if (k == 3) t.arbiter = [platform, t.buyer, t.worker, here][(r >> 8) % 4];
        else if (k == 4) t.fundBy = uint64(block.timestamp - 1); else if (k == 5) t.reviewWindow = 0; else if (k == 6) t.arbiterWindow = t.arbiter == address(0) ? 5 : 0;
        else if (k == 7) t.reviewWindow = uint32(MAX_WINDOW + 1); else if (k == 8) t.worker = [address(0), here, platform][(r >> 8) % 3]; else t.submitBy = uint64(block.timestamp + MAX_WINDOW + 1);
    }
    function _valid(MissionEscrow.Terms memory t) private view returns (bool) {
        if (t.amount == 0 || t.feeBps > CAP || t.fallbackBps >= BPS) return false;
        if (t.buyer == t.worker || t.worker == address(0) || t.worker == platform || t.worker == here || t.buyer == platform || t.buyer == here) return false;
        if (t.arbiter == t.buyer || t.arbiter == t.worker || t.arbiter == platform || t.arbiter == here) return false;
        if (block.timestamp > t.fundBy || t.fundBy >= t.submitBy || t.submitBy > block.timestamp + MAX_WINDOW) return false;
        if (t.reviewWindow == 0 || t.reviewWindow > MAX_WINDOW || t.arbiterWindow > MAX_WINDOW) return false;
        return t.arbiter == address(0) ? t.arbiterWindow == 0 : t.arbiterWindow > 0;
    }
    function _fund(uint256 seed, bool plain) private {
        MissionEscrow.Terms memory t = _terms(seed);
        if (!plain && _r(seed, 20) % 5 == 0) _twist(t, _r(seed, 21));
        if (!plain && _r(seed, 22) % 100 < 8 && ids.length > 0) t = sh[ids[_r(seed, 23) % ids.length]].t; // terms already used once
        bytes32 id = escrow.dealId(t); address caller = plain ? t.buyer : _who(_r(seed, 24), t.buyer);
        bool genuine = true; bytes memory s;
        if (t.worker == address(0) || keyOf[t.worker] == 0) { genuine = false; s = _sig(attacker, id); }
        else if (!plain && _r(seed, 25) % 10 == 0) { genuine = false; uint256 k = _r(seed, 26) % 5;
            if (k == 0) s = _sig(attacker, id); else if (k == 1) s = _sig(t.buyer, id); else if (k == 2) s = _sig(t.worker, keccak256(abi.encode(id))); else if (k == 3) s = "";
            else { (uint8 v, bytes32 r, bytes32 ss) = vm.sign(keyOf[t.worker], id); s = abi.encodePacked(r, bytes32(ORDER - uint256(ss)), v == 27 ? uint8(28) : uint8(27)); } }
        else s = _sig(t.worker, id);
        bool must = _valid(t) && caller == t.buyer && !known[id] && genuine && !_blocked(t.buyer) && bal[t.buyer] >= t.amount;
        if (_call(caller, abi.encodeCall(MissionEscrow.fund, (t, s)), must, "fund")) {
            known[id] = true; ids.push(id); Shadow storage n = sh[id]; n.t = t; n.state = 1; bal[t.buyer] -= t.amount; bal[here] += t.amount;
        }
        _check("fund");
    }
    function submit(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 2); Shadow storage s = sh[id]; address caller = _who(_r(seed, 1), s.t.worker); bytes32 hash = _r(seed, 2) % 20 == 0 ? bytes32(0) : bytes32(1 + _r(seed, 3) % 3);
        bool must = _open(s) && (s.state == 1 || s.state == 2) && caller == s.t.worker && block.timestamp <= s.t.submitBy && hash != bytes32(0);
        if (_call(caller, abi.encodeCall(MissionEscrow.submit, (id, hash)), must, "submit")) { s.state = 2; s.hash = hash; s.submittedAt = uint64(block.timestamp); }
        _check("submit");
    }
    function accept(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 12); Shadow storage s = sh[id]; address caller = _who(_r(seed, 1), s.t.buyer); bytes32 hash = _r(seed, 2) % 5 != 0 ? s.hash : bytes32(1 + _r(seed, 3) % 3);
        bool must = _open(s) && (s.state == 2 || s.state == 3) && caller == s.t.buyer && hash == s.hash;
        if (_call(caller, abi.encodeCall(MissionEscrow.accept, (id, hash)), must, "accept")) _close(s, BPS, "accept");
        _check("accept");
    }
    function dispute(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 4); Shadow storage s = sh[id]; address caller = _who(_r(seed, 1), s.t.buyer);
        bool must = _open(s) && s.state == 2 && caller == s.t.buyer && block.timestamp <= uint256(s.submittedAt) + s.t.reviewWindow;
        if (_call(caller, abi.encodeCall(MissionEscrow.dispute, (id)), must, "dispute")) { if (s.t.arbiter == address(0)) _close(s, s.t.fallbackBps, "dispute-no-arbiter"); else { s.state = 3; s.disputedAt = uint64(block.timestamp); } }
        _check("dispute");
    }
    function resolve(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 8); Shadow storage s = sh[id]; address caller = _who(_r(seed, 1), s.t.arbiter); uint16 split = _bps(_r(seed, 2));
        bool must = _open(s) && s.state == 3 && caller == s.t.arbiter && block.timestamp <= uint256(s.disputedAt) + s.t.arbiterWindow && split <= BPS;
        if (_call(caller, abi.encodeCall(MissionEscrow.resolve, (id, split)), must, "resolve")) _close(s, split, "resolve");
        _check("resolve");
    }
    function release(uint256 seed) external {
        if (_r(seed, 9) % 3 != 0) return; // a worker gives a job back less often than the other acts happen
        bytes32 id = _anyDeal(seed, 14); Shadow storage s = sh[id]; address caller = _who(_r(seed, 1), s.t.worker);
        if (_call(caller, abi.encodeCall(MissionEscrow.release, (id)), _open(s) && caller == s.t.worker, "release")) _close(s, 0, "release");
        _check("release");
    }
    function settle(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 14); Shadow storage s = sh[id]; uint16 split = _bps(_r(seed, 1));
        uint64 deadline = uint64(block.timestamp + 1 days);
        bytes32 art = s.hash;
        bytes32 digest = escrow.settleDigest(id, art, split, deadline);
        uint256 forged = _r(seed, 2) % 10 < 3 ? _r(seed, 3) % 5 : 99; address b = s.t.buyer == address(0) ? attacker : s.t.buyer; address w = s.t.worker == address(0) ? attacker : s.t.worker;
        bytes memory sigB = forged == 0 ? _sig(attacker, digest) : forged == 1 ? _sig(w, digest) : forged == 2 ? _sig(b, escrow.settleDigest(id, art, uint16((uint256(split) + 1) % BPS), deadline)) : forged == 3 ? bytes("") : _sig(b, digest);
        bytes memory sigW = forged == 4 ? _sig(b, digest) : _sig(w, digest);
        address caller = everyone[_r(seed, 4) % everyone.length];
        if (_call(caller, abi.encodeCall(MissionEscrow.settle, (id, art, split, deadline, sigB, sigW)), _open(s) && split <= BPS && forged == 99, "settle")) _close(s, split, "settle");
        _check("settle");
    }
    function poke(uint256 seed) external {
        bytes32 id = _anyDeal(seed, 14); Shadow storage s = sh[id]; address caller = everyone[_r(seed, 1) % everyone.length];
        (bool due, uint256 split, bytes32 why) = _due(s);
        if (_call(caller, abi.encodeCall(MissionEscrow.poke, (id)), _open(s) && due, "poke")) {
            if (why == "escalate") { s.state = 3; s.disputedAt = uint64(block.timestamp); }
            else _close(s, split, why);
        }
        _check("poke");
    }
    function withdraw(uint256 seed) external {
        address caller = everyone[_r(seed, 1) % everyone.length]; uint256 owed = credit[caller];
        if (_call(caller, abi.encodeCall(MissionEscrow.withdraw, ()), owed > 0 && !_blocked(caller), "withdraw")) { credit[caller] = 0; bal[caller] += owed; bal[here] -= owed; }
        _check("withdraw");
    }
    /// Half of the time steps land exactly ON a clock's last second or one second past it: the rules turn there.
    function time(uint256 seed) external {
        uint256 now_ = block.timestamp; uint256 to = now_ + [uint256(1), 3600, 1 days, 3 days, 12 days, 1 + _r(seed, 1) % 86_400][_r(seed, 2) % 6];
        if (_r(seed, 3) % 2 == 0 && ids.length > 0) { Shadow storage s = sh[_anyDeal(_r(seed, 4), 14)];
            if (_open(s)) { uint256 k = _r(seed, 5) % 4; uint256 edge = k == 0 ? s.t.fundBy : k == 1 ? s.t.submitBy : k == 2 && s.state >= 2 ? uint256(s.submittedAt) + s.t.reviewWindow : s.state == 3 ? uint256(s.disputedAt) + s.t.arbiterWindow : s.t.submitBy;
                edge += _r(seed, 6) % 2; if (edge >= now_) to = edge; } }
        vm.warp(to);
    }
    function freeze(uint256 seed) external {
        if (_r(seed, 9) % 3 != 0) return;
        address a = _r(seed, 1) % 10 == 0 ? here : everyone[_r(seed, 2) % everyone.length];
        if (token.frozen(a)) { token.setFrozen(a, false); frozenCount--; } else if (frozenCount < 3) { token.setFrozen(a, true); frozenCount++; }
    }

    // ---- read by the test ----
    function dealCount() external view returns (uint256) { return ids.length; }
    function everyoneCount() external view returns (uint256) { return everyone.length; }
    /// What the contract itself says it owes: the amounts of its open deals plus every credit.
    function owedByContract() external view returns (uint256 sum) {
        for (uint256 i = 0; i < ids.length; i++) { MissionEscrow.Deal memory d = escrow.deal(ids[i]); if (d.state != MissionEscrow.State.Closed) sum += d.amount; }
        for (uint256 i = 0; i < everyone.length; i++) sum += escrow.credits(everyone[i]);
    }
    function outsidersUnchanged() external view returns (bool) {
        address[4] memory o = [arbiters[0], arbiters[1], stranger, attacker];
        for (uint256 i = 0; i < 4; i++) if (token.balanceOf(o[i]) + escrow.credits(o[i]) != START) return false;
        return token.balanceOf(platform) + escrow.credits(platform) == START + fees;
    }
    function totalUnits() external view returns (uint256 sum) { for (uint256 i = 0; i < everyone.length; i++) sum += token.balanceOf(everyone[i]); sum += token.balanceOf(here); }
    /// Invariant 4: with enough time, ONE call by a stranger ends every open deal; then every credit can be taken out and the escrow is empty.
    function finish() external {
        vm.warp(block.timestamp + 2 * MAX_WINDOW);
        for (uint256 i = 0; i < ids.length; i++) { Shadow storage s = sh[ids[i]]; if (s.state == 4) continue; (bool due, uint256 split, bytes32 why) = _due(s);
            if (!due) _break("an open deal has no clock that ends it");
            if (_call(stranger, abi.encodeCall(MissionEscrow.poke, (ids[i])), true, "final poke")) {
                if (why == "escalate") {
                    s.state = 3; s.disputedAt = uint64(block.timestamp);
                    vm.warp(block.timestamp + uint256(s.t.arbiterWindow) + 1);
                    (bool due2, uint256 split2, bytes32 why2) = _due(s);
                    if (!due2) _break("an escalated deal has no clock that ends it");
                    if (_call(stranger, abi.encodeCall(MissionEscrow.poke, (ids[i])), true, "final poke after escalate")) _close(s, split2, why2);
                } else {
                    _close(s, split, why);
                }
            } }
        for (uint256 i = 0; i < everyone.length; i++) if (token.frozen(everyone[i])) token.setFrozen(everyone[i], false);
        if (token.frozen(here)) token.setFrozen(here, false);
        for (uint256 i = 0; i < everyone.length; i++) { address a = everyone[i]; uint256 owed = credit[a]; if (owed == 0) continue;
            if (_call(a, abi.encodeCall(MissionEscrow.withdraw, ()), true, "final withdraw")) { credit[a] = 0; bal[a] += owed; bal[here] -= owed; } }
        _check("finish");
        if (token.balanceOf(here) != 0) _break("money is left in the escrow after every deal ended and every credit was taken");
    }
}
