// SPDX-License-Identifier: UNLICENSED
// One hand-written attack per known class, against the contract on a local in-process chain:
// reentrancy, replay on another chain or contract, signature reuse, front running, fee or rounding theft, a token that lies. Plus: a caller who starves a payment of gas.
pragma solidity 0.8.39;

import {Base} from "./Base.sol";
import {MissionEscrow} from "../contracts/MissionEscrow.sol";
import {TestToken, IHooked} from "./TestToken.sol";

/// A buyer that is a contract and, while it is being paid, calls back into the escrow to be paid again.
contract Reenterer is IHooked {
    MissionEscrow public immutable escrow; bytes32 public other; bool public swallow; uint256 public tries; bytes4 public lastError;
    constructor(MissionEscrow e) { escrow = e; }
    function arm(bytes32 other_, bool swallow_) external { other = other_; swallow = swallow_; }
    function fund(MissionEscrow.Terms calldata t, bytes calldata s) external returns (bytes32) { return escrow.fund(t, s); }
    function approve(TestToken token) external { token.approve(address(escrow), type(uint256).max); }
    function withdraw() external { escrow.withdraw(); }
    function onTokens(address, uint256) external {
        tries++;
        if (swallow) {
            try escrow.poke(other) { revert("second payout went through"); } catch (bytes memory why) { lastError = bytes4(why); }
            try escrow.withdraw() { revert("withdraw went through"); } catch (bytes memory why) { lastError = bytes4(why); }
        } else { escrow.poke(other); }
    }
}

contract AttacksTest is Base {
    bytes32 internal constant A = keccak256("artifact");
    bytes32 internal constant B = keccak256("another artifact");
    uint256 internal constant ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function _twoDealsOf(Reenterer r) private returns (bytes32 id1, bytes32 id2) {
        token.mint(address(r), START); r.approve(token);
        MissionEscrow.Terms memory t = terms(); t.buyer = address(r);
        id1 = r.fund(t, sig(workerKey, escrow.dealId(t)));
        t.salt = 2; id2 = r.fund(t, sig(workerKey, escrow.dealId(t)));
        token.setHooked(address(r), true);
        vm.warp(T0 + 10 * DAY + 1); // both deals: no delivery, a refund to the buyer is due
    }

    function test_attack_reentrancy_a_buyer_called_back_while_paid_is_paid_once() public {
        Reenterer r = new Reenterer(escrow); (bytes32 id1, bytes32 id2) = _twoDealsOf(r);
        r.arm(id2, true); // it catches the refusals and lets its own payment stand
        escrow.poke(id1);
        assertEq(r.tries(), 1); assertEq(r.lastError(), MissionEscrow.Reentered.selector);
        assertEq(uint8(stateOf(id1)), uint8(MissionEscrow.State.Closed)); assertEq(uint8(stateOf(id2)), uint8(MissionEscrow.State.Funded));
        assertEq(bal(address(r)), START - 100_000); assertEq(bal(address(escrow)), 100_000); assertEq(escrow.credits(address(r)), 0);
    }

    function test_attack_reentrancy_a_callback_that_fails_turns_the_payment_into_a_credit_not_a_second_payout() public {
        Reenterer r = new Reenterer(escrow); (bytes32 id1, bytes32 id2) = _twoDealsOf(r);
        r.arm(id2, false); // its callback fails on the refusal, so the token's transfer to it fails
        escrow.poke(id1);
        assertEq(uint8(stateOf(id1)), uint8(MissionEscrow.State.Closed)); assertEq(uint8(stateOf(id2)), uint8(MissionEscrow.State.Funded));
        assertEq(bal(address(r)), START - 200_000); assertEq(escrow.credits(address(r)), 100_000); assertEq(bal(address(escrow)), 200_000);
        vm.expectRevert(MissionEscrow.TransferFailed.selector); r.withdraw(); // taking the credit out while calling back fails as a whole; the credit stays
        assertEq(escrow.credits(address(r)), 100_000);
        token.setHooked(address(r), false); r.withdraw();
        assertEq(bal(address(r)), START - 100_000); assertEq(escrow.credits(address(r)), 0); assertEq(bal(address(escrow)), 100_000);
    }

    function test_attack_replay_on_another_contract_or_chain() public {
        MissionEscrow.Terms memory t = terms(); bytes32 idHere = escrow.dealId(t); bytes memory workerSig = sig(workerKey, idHere);
        MissionEscrow other = new MissionEscrow(address(token), platform, CAP);
        vm.prank(buyer); token.approve(address(other), type(uint256).max);
        assertTrue(other.dealId(t) != idHere);
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); other.fund(t, workerSig);
        // The same contract address on another chain: the id moves with the chain id, and the signature no longer fits.
        vm.chainId(1);
        assertTrue(escrow.dealId(t) != idHere);
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); escrow.fund(t, workerSig);
        vm.chainId(31337);
        bytes32 id = fund(t); bytes32 d = escrow.settleDigest(id, bytes32(0), 0, uint64(T0 + DAY));
        bytes memory bs = sig(buyerKey, d); bytes memory ws = sig(workerKey, d);
        bytes32 idOther; { bytes memory s2 = sig(workerKey, other.dealId(t)); vm.prank(buyer); idOther = other.fund(t, s2); }
        vm.expectRevert(MissionEscrow.BadSignature.selector); other.settle(idOther, bytes32(0), 0, uint64(T0 + DAY), bs, ws);
        vm.chainId(1); vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id, bytes32(0), 0, uint64(T0 + DAY), bs, ws);
    }

    function test_attack_signature_reuse() public {
        MissionEscrow.Terms memory t = terms(); bytes32 id0 = escrow.dealId(t); bytes memory workerSig = sig(workerKey, id0);
        vm.prank(buyer); bytes32 id = escrow.fund(t, workerSig);
        vm.expectRevert(MissionEscrow.Exists.selector); vm.prank(buyer); escrow.fund(t, workerSig);
        MissionEscrow.Terms memory bigger = terms(); bigger.amount = 900_000;
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); escrow.fund(bigger, workerSig);
        vm.prank(worker); escrow.release(id);
        vm.expectRevert(MissionEscrow.Exists.selector); vm.prank(buyer); escrow.fund(t, workerSig); // closed terms cannot be funded again: one signature, one payment by the buyer
        // A flipped twin of a valid signature (same r, the other s) and odd v values are refused.
        MissionEscrow.Terms memory t2 = terms(); t2.salt = 2; bytes32 d2 = escrow.dealId(t2);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(workerKey, d2);
        bytes memory twin = abi.encodePacked(r, bytes32(ORDER - uint256(s)), v == 27 ? uint8(28) : uint8(27));
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); escrow.fund(t2, twin);
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); escrow.fund(t2, abi.encodePacked(r, s, uint8(v - 27)));
        vm.expectRevert(MissionEscrow.BadSignature.selector); vm.prank(buyer); escrow.fund(t2, abi.encodePacked(r, s));
        vm.prank(buyer); bytes32 id2 = escrow.fund(t2, abi.encodePacked(r, s, v));
        MissionEscrow.Terms memory t3 = terms(); t3.salt = 3; bytes32 id3 = fund(t3);
        bytes32 digest2 = escrow.settleDigest(id2, bytes32(0), 0, uint64(T0 + DAY)); bytes memory bs = sig(buyerKey, digest2); bytes memory ws = sig(workerKey, digest2);
        vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id3, bytes32(0), 0, uint64(T0 + DAY), bs, ws);
        vm.expectRevert(MissionEscrow.BadSignature.selector); escrow.settle(id2, bytes32(0), 1, uint64(T0 + DAY), bs, ws);
        escrow.settle(id2, bytes32(0), 0, uint64(T0 + DAY), bs, ws);
        vm.expectRevert(MissionEscrow.NotOpen.selector); escrow.settle(id2, bytes32(0), 0, uint64(T0 + DAY), bs, ws);
        assertEq(uint8(stateOf(id3)), uint8(MissionEscrow.State.Funded));
    }

    function test_attack_front_running() public {
        bytes32 id = fund(terms());
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id, A);
        vm.warp(T0 + DAY + 1); vm.prank(worker); escrow.submit(id, B); // the worker sees the accept coming and swaps the delivery first
        vm.expectRevert(MissionEscrow.OtherArtifact.selector); vm.prank(buyer); escrow.accept(id, A);
        assertEq(bal(worker), 0);
        vm.warp(T0 + 4 * DAY + 1); vm.prank(buyer); escrow.dispute(id); // the swap restarted the buyer's review window
        MissionEscrow.Terms memory t2 = terms(); t2.salt = 2; bytes memory seen = sig(workerKey, escrow.dealId(t2));
        token.mint(stranger, START); vm.prank(stranger); token.approve(address(escrow), type(uint256).max);
        vm.expectRevert(MissionEscrow.NotBuyer.selector); vm.prank(stranger); escrow.fund(t2, seen); // a seen signature funds nothing for anyone but the named buyer
        vm.warp(T0); MissionEscrow.Terms memory t3 = terms(); t3.salt = 3; bytes32 id3 = fund(t3);
        vm.warp(T0 + DAY); vm.prank(worker); escrow.submit(id3, A);
        vm.warp(T0 + 4 * DAY + 1); vm.expectRevert(MissionEscrow.TooLate.selector); vm.prank(buyer); escrow.dispute(id3); // a buyer who waited out the window cannot jump ahead of the poke
    }

    /// Fee and rounding: for any amount, fee and split, every unit is accounted, the fee never exceeds its share and never comes from a refund.
    function testFuzz_attack_fee_and_rounding(uint128 amount, uint16 feeBps, uint16 bps) public {
        amount = uint128(bound(amount, 1, type(uint128).max)); feeBps = uint16(bound(feeBps, 0, CAP)); bps = uint16(bound(bps, 0, 10_000));
        token.mint(buyer, amount);
        MissionEscrow.Terms memory t = terms(); t.amount = amount; t.feeBps = feeBps;
        bytes32 id = fund(t); bytes32 d = escrow.settleDigest(id, bytes32(0), bps, uint64(T0 + DAY));
        escrow.settle(id, bytes32(0), bps, uint64(T0 + DAY), sig(buyerKey, d), sig(workerKey, d));
        uint256 back = bal(buyer) - START; uint256 part = bal(worker) + bal(platform);
        assertEq(bal(worker) + bal(platform) + back, amount); assertEq(bal(address(escrow)), 0);
        assertLe(bal(platform) * 10_000, part * feeBps); assertLe(part * 10_000, uint256(amount) * bps);
        if (bps == 0) { assertEq(bal(worker), 0); assertEq(bal(platform), 0); }
    }

    function test_attack_a_token_that_lies() public {
        token.setKeepBps(100); _fundRefused(MissionEscrow.AmountNotReceived.selector); token.setKeepBps(0);
        token.setSayYesMoveNothing(true); _fundRefused(MissionEscrow.AmountNotReceived.selector); token.setSayYesMoveNothing(false);
        assertMoney(0, 0, START, 0, "failed fundings left nothing");
        // The token refuses to pay the worker: the deal still closes, the buyer and the fee are paid, the worker's part waits as the worker's own credit.
        bytes32 id = fund(terms()); bytes32 d = escrow.settleDigest(id, bytes32(0), 5000, uint64(T0 + DAY));
        token.setFrozen(worker, true);
        escrow.settle(id, bytes32(0), 5000, uint64(T0 + DAY), sig(buyerKey, d), sig(workerKey, d));
        assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Closed)); assertEq(escrow.credits(worker), 49_000);
        assertMoney(0, 1_000, 950_000, 49_000, "worker frozen");
        vm.expectRevert(MissionEscrow.TransferFailed.selector); vm.prank(worker); escrow.withdraw();
        address[4] memory thieves = [buyer, platform, stranger, arbiter];
        for (uint256 i = 0; i < 4; i++) { vm.expectRevert(MissionEscrow.NoCredit.selector); vm.prank(thieves[i]); escrow.withdraw(); }
        token.setFrozen(worker, false); vm.prank(worker); escrow.withdraw();
        assertEq(escrow.credits(worker), 0); assertMoney(49_000, 1_000, 950_000, 0, "credit taken");
        vm.expectRevert(MissionEscrow.NoCredit.selector); vm.prank(worker); escrow.withdraw();
    }
    function _fundRefused(bytes4 why) private { MissionEscrow.Terms memory t = terms(); bytes memory s = sig(workerKey, escrow.dealId(t)); vm.expectRevert(why); vm.prank(buyer); escrow.fund(t, s); }

    function test_a_token_that_returns_nothing_still_works() public {
        token.setNoReturnValue(true); // an old style: no answer on success, a revert on failure
        MissionEscrow.Terms memory t = terms(); bytes32 id = fund(t);
        vm.prank(worker); escrow.submit(id, A); vm.prank(buyer); escrow.accept(id, A);
        assertMoney(98_000, 2_000, 900_000, 0, "paid through a token without answers");
        t.amount = 5_000_000; t.salt = 2; bytes memory s = sig(workerKey, escrow.dealId(t));
        vm.expectRevert(MissionEscrow.TransferFailed.selector); vm.prank(buyer); escrow.fund(t, s);
    }

    /// A stranger chooses how much gas the closing call gets. Whatever the amount: either the whole call fails and nothing changed, or the deal closed and every unit
    /// is where the terms say, as a balance or as that party's credit. Starving a payment of gas can delay a party by one withdraw; it can never take a unit.
    function test_attack_gas_starved_close_never_loses_a_unit() public {
        uint256 closedWithCredit; uint256 closedPaid; uint256 failed;
        for (uint256 gasGiven = 20_000; gasGiven <= 260_000; gasGiven += 1_500) {
            uint256 snap = vm.snapshotState();
            bytes32 id = fund(terms()); bytes32 d = escrow.settleDigest(id, bytes32(0), 5000, uint64(T0 + DAY));
            bytes memory bs = sig(buyerKey, d); bytes memory ws = sig(workerKey, d);
            vm.prank(stranger);
            (bool ok, ) = address(escrow).call{gas: gasGiven}(abi.encodeCall(MissionEscrow.settle, (id, bytes32(0), 5000, uint64(T0 + DAY), bs, ws)));
            if (!ok) { failed++; assertEq(uint8(stateOf(id)), uint8(MissionEscrow.State.Funded)); assertEq(bal(address(escrow)), 100_000); }
            else {
                uint256 credits = escrow.credits(worker) + escrow.credits(platform) + escrow.credits(buyer);
                assertEq(bal(worker) + escrow.credits(worker), 49_000); assertEq(bal(platform) + escrow.credits(platform), 1_000); assertEq(bal(buyer) + escrow.credits(buyer), 950_000);
                assertEq(bal(address(escrow)), credits);
                if (credits > 0) closedWithCredit++; else closedPaid++;
            }
            vm.revertToState(snap);
        }
        emit log_named_uint("calls that failed whole", failed); emit log_named_uint("closed, all paid", closedPaid); emit log_named_uint("closed, a payment starved into a credit", closedWithCredit);
        assertGt(failed, 0); assertGt(closedPaid, 0);
    }
}
