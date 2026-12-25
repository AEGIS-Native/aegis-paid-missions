// SPDX-License-Identifier: UNLICENSED
// Shared setup of the LOCAL tests: one escrow, one pretend token, the parties, and real EIP-712 signatures made with keys that exist only inside a test run.
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {MissionEscrow} from "../contracts/MissionEscrow.sol";
import {TestToken} from "./TestToken.sol";

abstract contract Base is Test {
    uint256 internal constant DAY = 1 days;
    uint256 internal constant T0 = 1_800_000_000;
    uint16 internal constant CAP = 500;
    uint256 internal constant START = 1_000_000;

    TestToken internal token;
    MissionEscrow internal escrow;
    address internal buyer; uint256 internal buyerKey;
    address internal worker; uint256 internal workerKey;
    address internal arbiter; uint256 internal arbiterKey;
    address internal stranger; uint256 internal strangerKey;
    address internal platform = makeAddr("fee recipient");

    function setUp() public virtual {
        (buyer, buyerKey) = makeAddrAndKey("buyer");
        (worker, workerKey) = makeAddrAndKey("worker");
        (arbiter, arbiterKey) = makeAddrAndKey("arbiter");
        (stranger, strangerKey) = makeAddrAndKey("stranger");
        vm.warp(T0);
        token = new TestToken();
        escrow = new MissionEscrow(address(token), platform, CAP);
        token.mint(buyer, START);
        vm.prank(buyer); token.approve(address(escrow), type(uint256).max);
    }

    function terms() internal view returns (MissionEscrow.Terms memory t) {
        t = MissionEscrow.Terms({ buyer: buyer, worker: worker, amount: 100_000, feeBps: 200, termsHash: keccak256("terms-1"), fundBy: uint64(T0 + DAY), submitBy: uint64(T0 + 10 * DAY),
            reviewWindow: uint32(3 * DAY), arbiter: arbiter, arbiterWindow: uint32(7 * DAY), fallbackBps: 5000, salt: 1 });
    }
    function sig(uint256 key, bytes32 digest) internal pure returns (bytes memory) { (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest); return abi.encodePacked(r, s, v); }
    function fund(MissionEscrow.Terms memory t) internal returns (bytes32 id) {
        bytes memory workerSig = sig(workerKey, escrow.dealId(t));
        vm.prank(t.buyer); id = escrow.fund(t, workerSig);
    }
    function stateOf(bytes32 id) internal view returns (MissionEscrow.State) { return escrow.deal(id).state; }
    function bal(address a) internal view returns (uint256) { return token.balanceOf(a); }
    /// worker, fee recipient, buyer, escrow
    function assertMoney(uint256 w, uint256 f, uint256 b, uint256 e, string memory what) internal view {
        assertEq(bal(worker), w, string.concat(what, ": worker")); assertEq(bal(platform), f, string.concat(what, ": fee")); assertEq(bal(buyer), b, string.concat(what, ": buyer")); assertEq(bal(address(escrow)), e, string.concat(what, ": escrow"));
    }
}
