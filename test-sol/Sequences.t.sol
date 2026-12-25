// SPDX-License-Identifier: UNLICENSED
// Random call sequences against the contract (never pays twice, never more than deposited, no money stuck).
// One forge "run" is one sequence: `depth` calls chosen by the fuzzer among the Handler's acts. After EVERY call the invariants below are checked.
// The number of sequences is the profile's `invariant.runs` (FOUNDRY_INVARIANT_RUNS); the seed is `--fuzz-seed`.
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {Handler} from "./Handler.sol";

contract SequencesTest is Test {
    Handler internal h;
    function setUp() public {
        h = new Handler();
        targetContract(address(h));
        bytes4[] memory acts = new bytes4[](12);
        acts[0] = Handler.fund.selector; acts[1] = Handler.fundPlain.selector; acts[2] = Handler.submit.selector; acts[3] = Handler.accept.selector; acts[4] = Handler.dispute.selector; acts[5] = Handler.resolve.selector;
        acts[6] = Handler.release.selector; acts[7] = Handler.settle.selector; acts[8] = Handler.poke.selector; acts[9] = Handler.withdraw.selector; acts[10] = Handler.time.selector; acts[11] = Handler.freeze.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: acts}));
    }
    /// Invariants 1, 2, 5, 6 and the agreement with the second reading of the rules, call by call.
    function invariant_contract_agrees_with_the_rules_on_every_call() public view { assertEq(h.broken(), "", "first break of this sequence"); }
    /// Invariant 3: the contract holds exactly what it owes: its open deals plus its unpaid credits. Read from the contract's own storage, not from the shadow.
    function invariant_escrow_balance_is_open_deals_plus_credits() public view { assertEq(h.token().balanceOf(h.here()), h.owedByContract()); }
    /// Invariant 5: nobody outside a deal gains or loses a unit; the fee recipient holds its start plus fees and nothing else.
    function invariant_outsiders_and_fee_recipient() public view { assertTrue(h.outsidersUnchanged()); }
    /// Invariants 1 and 2: no unit is made or lost anywhere.
    function invariant_units_are_conserved() public view { assertEq(h.totalUnits(), h.START() * h.everyoneCount()); }
    /// Invariant 4, at the end of every sequence: time plus one stranger's call ends every open deal, then the escrow can be emptied.
    function afterInvariant() public { h.finish(); assertEq(h.broken(), "", "liveness"); assertEq(h.token().balanceOf(h.here()), 0); }

    /// What the sequences reach: 400 sequences of 30 random acts, each on a fresh escrow as a forge run is, with the exits counted over all of them
    /// (forge resets the state between its runs, so its own counters cannot be added up).
    function test_what_the_random_acts_reach() public {
        bytes4[12] memory acts = [Handler.fund.selector, Handler.fundPlain.selector, Handler.submit.selector, Handler.accept.selector, Handler.dispute.selector, Handler.resolve.selector,
            Handler.release.selector, Handler.settle.selector, Handler.poke.selector, Handler.withdraw.selector, Handler.time.selector, Handler.freeze.selector];
        bytes32[8] memory whys = [bytes32("accept"), "no-delivery", "buyer-silent-fallback", "arbiter-silent", "dispute-no-arbiter", "resolve", "release", "settle"];
        uint256[8] memory reached; uint256 deals; uint256 accepted; uint256 refused; uint256 credits;
        for (uint256 q = 0; q < 400; q++) {
            Handler one = new Handler();
            for (uint256 i = 0; i < 30; i++) { uint256 r = uint256(keccak256(abi.encode("reach", q, i))); (bool ok, ) = address(one).call(abi.encodeWithSelector(acts[r % 12], r >> 8)); assertTrue(ok); }
            assertEq(one.broken(), "");
            one.finish(); assertEq(one.broken(), ""); assertEq(one.token().balanceOf(one.here()), 0);
            for (uint256 i = 0; i < 8; i++) reached[i] += one.exits(whys[i]);
            deals += one.dealCount(); accepted += one.accepted(); refused += one.refused(); credits += one.creditsMade();
        }
        for (uint256 i = 0; i < 8; i++) emit log_named_uint(string(abi.encodePacked(whys[i])), reached[i]);
        emit log_named_uint("deals funded", deals); emit log_named_uint("calls accepted", accepted); emit log_named_uint("calls refused", refused); emit log_named_uint("payments turned into credits", credits);
        for (uint256 i = 0; i < 8; i++) assertGt(reached[i], 0, "an exit the random acts never reach");
        assertGt(credits, 0);
    }
}
