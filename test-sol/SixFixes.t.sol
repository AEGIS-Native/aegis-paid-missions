// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { Test } from "forge-std/Test.sol";
import { MissionEscrow } from "../contracts/MissionEscrow.sol";
import { TestToken } from "./TestToken.sol";

/// Minimal local 2-of-3 multisig for testing MissionEscrow.resolve().
contract SimpleMultisig2of3 {
    address[3] public owners;
    uint256 public txCount;
    mapping(uint256 => mapping(address => bool)) public confirmed;
    mapping(uint256 => uint256) public confirmCount;
    mapping(uint256 => bool) public executed;
    mapping(uint256 => address) public targets;
    mapping(uint256 => bytes) public payloads;

    constructor(address o0, address o1, address o2) {
        owners = [o0, o1, o2];
    }

    function _isOwner(address a) internal view returns (bool) {
        return a == owners[0] || a == owners[1] || a == owners[2];
    }

    function propose(address target, bytes calldata data) external returns (uint256 txId) {
        require(_isOwner(msg.sender), "not owner");
        txId = txCount++;
        targets[txId] = target;
        payloads[txId] = data;
        confirmed[txId][msg.sender] = true;
        confirmCount[txId] = 1;
    }

    function confirmAndExecute(uint256 txId) external {
        require(_isOwner(msg.sender), "not owner");
        require(!executed[txId], "already executed");
        if (!confirmed[txId][msg.sender]) {
            confirmed[txId][msg.sender] = true;
            confirmCount[txId]++;
        }
        require(confirmCount[txId] >= 2, "need 2 of 3");
        executed[txId] = true;
        (bool ok, bytes memory ret) = targets[txId].call(payloads[txId]);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }
}

/// Minimal ERC-1271 smart wallet stub accepting a configured authorized signer.
contract MockERC1271Wallet {
    address public immutable ownerSigner;
    bytes4 private constant MAGIC = 0x1626ba7e;

    constructor(address ownerSigner_) {
        ownerSigner = ownerSigner_;
    }

    function approveToken(address token, address spender, uint256 amount) external {
        (bool ok, ) = token.call(abi.encodeWithSelector(0x095ea7b3, spender, amount));
        require(ok, "approve failed");
    }

    function fundEscrow(MissionEscrow e, MissionEscrow.Terms calldata t, bytes calldata sig) external returns (bytes32) {
        return e.fund(t, sig);
    }

    function submitEscrow(MissionEscrow e, bytes32 id, bytes32 hash) external {
        e.submit(id, hash);
    }

    function isValidSignature(bytes32 digest, bytes calldata sig) external view returns (bytes4) {
        if (sig.length != 65) return 0xffffffff;
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        return ecrecover(digest, v, r, s) == ownerSigner ? MAGIC : bytes4(0xffffffff);
    }
}

contract SixFixesTest is Test {
    TestToken token;
    MissionEscrow escrow;
    address feeRec = address(0xFEE);
    uint256 buyerPk = 0xB0B;
    uint256 workerPk = 0xA11CE;
    address buyer;
    address worker;
    SimpleMultisig2of3 multisig;

    function setUp() public {
        buyer = vm.addr(buyerPk);
        worker = vm.addr(workerPk);
        token = new TestToken();
        escrow = new MissionEscrow(address(token), feeRec, 500);
        multisig = new SimpleMultisig2of3(address(0x11), address(0x22), address(0x33));
        token.mint(buyer, 1_000_000);
        vm.prank(buyer);
        token.approve(address(escrow), type(uint256).max);
    }

    function _sig(uint256 pk, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    function _terms(address b, address w, address arb, uint256 salt) internal view returns (MissionEscrow.Terms memory) {
        return MissionEscrow.Terms({
            buyer: b,
            worker: w,
            amount: 10_000,
            feeBps: 500,
            termsHash: keccak256("terms"),
            fundBy: uint64(block.timestamp + 1 days),
            submitBy: uint64(block.timestamp + 2 days),
            reviewWindow: 1 days,
            arbiter: arb,
            arbiterWindow: arb == address(0) ? 0 : uint32(2 days),
            fallbackBps: 2_500,
            salt: salt
        });
    }

    function test_Fix1_BuyerSilenceEscalatesToArbiterNeverAutoPays() public {
        MissionEscrow.Terms memory t = _terms(buyer, worker, address(multisig), 1);
        bytes32 id = escrow.dealId(t);
        vm.prank(buyer);
        escrow.fund(t, _sig(workerPk, id));
        vm.prank(worker);
        escrow.submit(id, keccak256("art1"));

        vm.warp(block.timestamp + 1 days + 1);
        escrow.poke(id);
        MissionEscrow.Deal memory d = escrow.deal(id);
        assertEq(uint256(d.state), uint256(MissionEscrow.State.Disputed));
        assertEq(token.balanceOf(worker), 0);

        // If arbiter stays silent too, pre-signed fallbackBps applies.
        vm.warp(block.timestamp + 2 days + 1);
        escrow.poke(id);
        assertEq(uint256(escrow.deal(id).state), uint256(MissionEscrow.State.Closed));
        // fallbackBps=2500 -> workerPart=2500, fee=125, toWorker=2375, toBuyer=7500
        assertEq(token.balanceOf(worker), 2375);
        assertEq(token.balanceOf(feeRec), 125);
    }

    function test_Fix1_BuyerSilenceNoArbiterUsesFallbackSplit() public {
        MissionEscrow.Terms memory t = _terms(buyer, worker, address(0), 2);
        bytes32 id = escrow.dealId(t);
        vm.prank(buyer);
        escrow.fund(t, _sig(workerPk, id));
        vm.prank(worker);
        escrow.submit(id, keccak256("art1"));

        vm.warp(block.timestamp + 1 days + 1);
        escrow.poke(id);
        assertEq(uint256(escrow.deal(id).state), uint256(MissionEscrow.State.Closed));
        assertEq(token.balanceOf(worker), 2375);
        assertEq(token.balanceOf(feeRec), 125);
    }

    function test_Fix2_ResolveThroughReal2of3Multisig() public {
        MissionEscrow.Terms memory t = _terms(buyer, worker, address(multisig), 3);
        bytes32 id = escrow.dealId(t);
        vm.prank(buyer);
        escrow.fund(t, _sig(workerPk, id));
        vm.prank(worker);
        escrow.submit(id, keccak256("art1"));
        vm.prank(buyer);
        escrow.dispute(id);

        bytes memory callData = abi.encodeWithSelector(MissionEscrow.resolve.selector, id, uint16(6000));
        vm.prank(address(0x11));
        uint256 txId = multisig.propose(address(escrow), callData);

        // Single owner cannot execute.
        vm.prank(address(0x11));
        vm.expectRevert("need 2 of 3");
        multisig.confirmAndExecute(txId);

        // Second owner confirms and resolves cleanly.
        vm.prank(address(0x22));
        multisig.confirmAndExecute(txId);
        assertEq(uint256(escrow.deal(id).state), uint256(MissionEscrow.State.Closed));
        // workerPart=6000, fee=300, toWorker=5700, toBuyer=4000
        assertEq(token.balanceOf(worker), 5700);
        assertEq(token.balanceOf(feeRec), 300);
    }

    function test_Fix3_SettleBindsDeadlineAndArtifactHash() public {
        MissionEscrow.Terms memory t = _terms(buyer, worker, address(multisig), 4);
        bytes32 id = escrow.dealId(t);
        bytes32 art1 = keccak256("art1");
        bytes32 art2 = keccak256("art2");
        vm.prank(buyer);
        escrow.fund(t, _sig(workerPk, id));
        vm.prank(worker);
        escrow.submit(id, art1);

        uint64 deadline = uint64(block.timestamp + 100);
        bytes32 dig = escrow.settleDigest(id, art1, 5000, deadline);
        bytes memory bSig = _sig(buyerPk, dig);
        bytes memory wSig = _sig(workerPk, dig);

        // Wrong artifact fails.
        vm.expectRevert(MissionEscrow.OtherArtifact.selector);
        escrow.settle(id, art2, 5000, deadline, bSig, wSig);

        // After deadline fails.
        vm.warp(deadline + 1);
        vm.expectRevert(MissionEscrow.TooLate.selector);
        escrow.settle(id, art1, 5000, deadline, bSig, wSig);

        // Valid before deadline succeeds.
        vm.warp(deadline);
        escrow.settle(id, art1, 5000, deadline, bSig, wSig);
        assertEq(uint256(escrow.deal(id).state), uint256(MissionEscrow.State.Closed));
        assertEq(token.balanceOf(worker), 4750);
    }

    function test_Fix5_FrozenOrLowGasTurnsPaymentIntoCreditNeverLoss() public {
        MissionEscrow.Terms memory t = _terms(buyer, worker, address(0), 5);
        bytes32 id = escrow.dealId(t);
        bytes32 art = keccak256("art1");
        vm.prank(buyer);
        escrow.fund(t, _sig(workerPk, id));
        vm.prank(worker);
        escrow.submit(id, art);

        // Simulate transfer failure on worker (same fallback path as out-of-gas inside _pay).
        token.setFrozen(worker, true);
        vm.prank(buyer);
        escrow.accept(id, art);

        assertEq(escrow.credits(worker), 9500);
        assertEq(token.balanceOf(feeRec), 500);
        // Zero stuck loss: unfreeze & pull via withdraw().
        token.setFrozen(worker, false);
        vm.prank(worker);
        escrow.withdraw();
        assertEq(escrow.credits(worker), 0);
        assertEq(token.balanceOf(worker), 9500);
    }

    function test_Fix6_ERC1271ContractWalletsForBuyerAndWorker() public {
        MockERC1271Wallet buyerWallet = new MockERC1271Wallet(buyer);
        MockERC1271Wallet workerWallet = new MockERC1271Wallet(worker);
        token.mint(address(buyerWallet), 100_000);
        buyerWallet.approveToken(address(token), address(escrow), type(uint256).max);

        MissionEscrow.Terms memory t = _terms(address(buyerWallet), address(workerWallet), address(multisig), 6);
        bytes32 id = escrow.dealId(t);
        bytes32 art = keccak256("art-1271");

        bytes32 idGot = buyerWallet.fundEscrow(escrow, t, _sig(workerPk, id));
        assertEq(idGot, id);
        workerWallet.submitEscrow(escrow, id, art);

        uint64 deadline = uint64(block.timestamp + 100);
        bytes32 dig = escrow.settleDigest(id, art, 8000, deadline);
        escrow.settle(id, art, 8000, deadline, _sig(buyerPk, dig), _sig(workerPk, dig));
        assertEq(uint256(escrow.deal(id).state), uint256(MissionEscrow.State.Closed));
        assertEq(token.balanceOf(address(workerWallet)), 7600);
        assertEq(token.balanceOf(feeRec), 400);
    }
}
