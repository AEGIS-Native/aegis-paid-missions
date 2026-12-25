// SPDX-License-Identifier: UNLICENSED
// Every path of the page on the contract, on a local in-process chain: the happy path, every other exit, who may call what, and the terms refused at funding.
pragma solidity 0.8.39;

import {Base} from "./Base.sol";
import {MissionEscrow} from "../contracts/MissionEscrow.sol";

contract PathsTest is Base {
    bytes32 internal constant A = keccak256("artifact");

    function test_happy_path_fund_submit_accept() public {
        bytes32 id = fund(terms());
        assertMoney(0, 0, 900_000, 100_000, "funded");
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.prank(buyer); escrow.accept(id, A);
        assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Closed));
        assertMoney(98_000, 2_000, 900_000, 0, "paid");
        // Signed acts: buyer approve + fund + accept = 3; worker one signature + submit = 2.
    }

    function test_no_delivery_anyone_pokes_after_submitBy_all_back() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + 10 * DAY); vm.expectRevert(MissionEscrow.NotDue.selector); vm.prank(stranger); escrow.poke(id);
        vm.warp(T0 + 10 * DAY + 1); vm.prank(stranger); escrow.poke(id);
        assertMoney(0, 0, START, 0, "no delivery");
    }

    function test_buyer_silent_after_review_window_escalates_to_arbiter() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.warp(T0 + 4 * DAY); vm.expectRevert(MissionEscrow.NotDue.selector); vm.prank(stranger); escrow.poke(id);
        vm.warp(T0 + 4 * DAY + 1); vm.prank(stranger); escrow.poke(id);
        assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Disputed));
        assertEq(bal(worker), 0);
    }

    function test_dispute_arbiter_splits() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.warp(T0 + 2 * DAY); vm.prank(buyer); escrow.dispute(id);
        vm.warp(T0 + 3 * DAY); vm.prank(arbiter); escrow.resolve(id, 3000);
        assertMoney(29_400, 600, 970_000, 0, "resolved 30");
    }

    function test_dispute_arbiter_silent_fallback() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.warp(T0 + 2 * DAY); vm.prank(buyer); escrow.dispute(id);
        vm.warp(T0 + 9 * DAY); vm.expectRevert(MissionEscrow.NotDue.selector); escrow.poke(id);
        vm.warp(T0 + 9 * DAY + 1); escrow.poke(id);
        assertMoney(49_000, 1_000, 950_000, 0, "arbiter silent");
    }

    function test_dispute_then_buyer_accepts_after_all() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.prank(buyer); escrow.dispute(id);
        vm.prank(buyer); escrow.accept(id, A);
        assertMoney(98_000, 2_000, 900_000, 0, "accept in dispute");
    }

    function test_worker_releases_and_both_settle() public {
        bytes32 id = fund(terms());
        vm.prank(worker); escrow.release(id);
        assertMoney(0, 0, START, 0, "release");
        assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Closed));
        vm.expectRevert(MissionEscrow.NotOpen.selector); vm.prank(worker); escrow.release(id); // a released deal is closed: it cannot pay a second time
        MissionEscrow.Terms memory t = terms(); t.salt = 2;
        bytes32 id2 = fund(t); uint64 dl = uint64(block.timestamp + DAY); bytes32 d = escrow.settleDigest(id2, bytes32(0), 6000, dl);
        vm.prank(stranger); escrow.settle(id2, bytes32(0), 6000, dl, sig(buyerKey, d), sig(workerKey, d));
        assertMoney(58_800, 1_200, 940_000, 0, "settle 60");
    }

    function test_no_arbiter_dispute_applies_fallback_at_once() public {
        MissionEscrow.Terms memory t = terms(); t.arbiter = address(0); t.arbiterWindow = 0; t.fallbackBps = 2500;
        bytes32 id = fund(t);
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.prank(buyer); escrow.dispute(id);
        assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Closed));
        assertMoney(24_500, 500, 975_000, 0, "no arbiter");
    }

    function test_wrong_party_state_or_time_is_refused() public {
        bytes32 id = fund(terms()); uint64 dl = uint64(block.timestamp + DAY); bytes32 d = escrow.settleDigest(id, bytes32(0), 6000, dl);
        vm.expectRevert(MissionEscrow.NotWorker.selector); vm.prank(buyer); escrow.submit(id, A);
        vm.expectRevert(MissionEscrow.NotWorker.selector); vm.prank(stranger); escrow.submit(id, A);
        vm.expectRevert(MissionEscrow.BadHash.selector); vm.prank(worker); escrow.submit(id, bytes32(0));
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(buyer); escrow.accept(id, A);
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(buyer); escrow.dispute(id);
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(arbiter); escrow.resolve(id, 1);
        vm.expectRevert(MissionEscrow.NotWorker.selector); vm.prank(buyer); escrow.release(id);
        vm.expectRevert(MissionEscrow.NotWorker.selector); vm.prank(platform); escrow.release(id);
        vm.expectRevert(MissionEscrow.NotDue.selector); vm.prank(platform); escrow.poke(id);
        vm.expectRevert(MissionEscrow.NoCredit.selector); vm.prank(platform); escrow.withdraw();
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(platform); escrow.settle(id, bytes32(0), 6000, dl, sig(buyerKey, d), sig(strangerKey, d));
        vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id, bytes32(0), 6000, dl, sig(buyerKey, d), "");
        vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id, bytes32(0), 7000, dl, sig(buyerKey, d), sig(workerKey, d));
        vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id, bytes32(0), 6000, dl, sig(workerKey, d), sig(buyerKey, d));
        vm.expectRevert(MissionEscrow.BadSplit.selector); escrow.settle(id, bytes32(0), 10_001, dl, "", "");
        vm.expectRevert(MissionEscrow.NotOpen.selector); escrow.poke(keccak256("no such deal"));
        vm.warp(T0 + 10 * DAY + 1); vm.expectRevert(MissionEscrow.TooLate.selector); vm.prank(worker); escrow.submit(id, A);
        assertMoney(0, 0, 900_000, 100_000, "nothing moved");

        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.expectRevert(MissionEscrow.NotBuyer.selector); vm.prank(worker); escrow.accept(id, A);
        vm.expectRevert(MissionEscrow.NotBuyer.selector); vm.prank(stranger); escrow.accept(id, A);
        vm.expectRevert(MissionEscrow.NotBuyer.selector); vm.prank(worker); escrow.dispute(id);
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(arbiter); escrow.resolve(id, 1);
        vm.warp(T0 + 4 * DAY + 1); vm.expectRevert(MissionEscrow.TooLate.selector); vm.prank(buyer); escrow.dispute(id);

        vm.warp(T0 + 2 * DAY); vm.prank(buyer); escrow.dispute(id);
        vm.expectRevert(MissionEscrow.NotArbiter.selector); vm.prank(buyer); escrow.resolve(id, 0);
        vm.expectRevert(MissionEscrow.NotArbiter.selector); vm.prank(platform); escrow.resolve(id, 0);
        vm.expectRevert(MissionEscrow.BadSplit.selector); vm.prank(arbiter); escrow.resolve(id, 10_001);
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(worker); escrow.submit(id, A);
        vm.expectRevert(MissionEscrow.BadState.selector); vm.prank(buyer); escrow.dispute(id);
        vm.warp(T0 + 9 * DAY + 1); vm.expectRevert(MissionEscrow.TooLate.selector); vm.prank(arbiter); escrow.resolve(id, 1);
        vm.warp(T0 + 3 * DAY); vm.prank(arbiter); escrow.resolve(id, 5000);

        vm.expectRevert(MissionEscrow.NotOpen.selector); vm.prank(buyer); escrow.accept(id, A);
        vm.expectRevert(MissionEscrow.NotOpen.selector); vm.prank(worker); escrow.release(id);
        vm.expectRevert(MissionEscrow.NotOpen.selector); vm.warp(T0 + 99 * DAY); escrow.poke(id);
        vm.expectRevert(MissionEscrow.NotOpen.selector); vm.prank(arbiter); escrow.resolve(id, 1);
        assertMoney(49_000, 1_000, 950_000, 0, "closed once");
    }

    function _refused(MissionEscrow.Terms memory t, bytes4 why) private {
        bytes memory workerSig = sig(workerKey, escrow.dealId(t));
        vm.expectRevert(why); vm.prank(buyer); escrow.fund(t, workerSig);
    }
    function test_terms_refused_at_funding() public {
        MissionEscrow.Terms memory t;
        t = terms(); t.feeBps = CAP + 1; _refused(t, MissionEscrow.BadTerms.selector);
        t = terms(); t.amount = 0; _refused(t, MissionEscrow.BadTerms.selector);
        t = terms(); t.fallbackBps = 10_000; _refused(t, MissionEscrow.BadTerms.selector);
        t = terms(); t.arbiter = address(0); t.arbiterWindow = 0; t.fallbackBps = 10_000; _refused(t, MissionEscrow.BadTerms.selector);
        t = terms(); t.fallbackBps = 10_001; _refused(t, MissionEscrow.BadTerms.selector);
        t = terms(); t.worker = buyer; _refused(t, MissionEscrow.BadParty.selector);
        t = terms(); t.worker = platform; _refused(t, MissionEscrow.BadParty.selector);
        t = terms(); t.worker = address(0); _refused(t, MissionEscrow.BadParty.selector);
        t = terms(); t.worker = address(escrow); _refused(t, MissionEscrow.BadParty.selector);
        t = terms(); t.arbiter = platform; _refused(t, MissionEscrow.BadArbiter.selector);
        t = terms(); t.arbiter = buyer; _refused(t, MissionEscrow.BadArbiter.selector);
        t = terms(); t.arbiter = worker; _refused(t, MissionEscrow.BadArbiter.selector);
        t = terms(); t.arbiter = address(escrow); _refused(t, MissionEscrow.BadArbiter.selector);
        t = terms(); t.fundBy = uint64(T0 - 1); _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.submitBy = t.fundBy; _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.submitBy = uint64(T0 + 366 * DAY); _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.reviewWindow = 0; _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.reviewWindow = uint32(366 * DAY); _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.arbiterWindow = uint32(366 * DAY); _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.arbiterWindow = 0; _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.arbiter = address(0); _refused(t, MissionEscrow.BadTime.selector);
        t = terms(); t.amount = 2_000_000; _refused(t, MissionEscrow.TransferFailed.selector);
        t = terms(); bytes memory s = sig(workerKey, escrow.dealId(t));
        vm.expectRevert(MissionEscrow.NotBuyer.selector); vm.prank(stranger); escrow.fund(t, s);
        assertMoney(0, 0, START, 0, "nothing funded");
        vm.expectRevert(MissionEscrow.BadTerms.selector); new MissionEscrow(address(token), platform, 10_001);
        vm.expectRevert(MissionEscrow.BadTerms.selector); new MissionEscrow(address(token), address(0), 100);
        vm.expectRevert(MissionEscrow.BadTerms.selector); new MissionEscrow(stranger, platform, 100);
    }
}
