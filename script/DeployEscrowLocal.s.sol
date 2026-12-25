// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { Script } from "forge-std/Script.sol";
import { console2 } from "forge-std/console2.sol";
import { MissionEscrow } from "../contracts/MissionEscrow.sol";
import { TestToken } from "../test-sol/TestToken.sol";

/// @title DeployEscrowLocal — Local chain (chainId 31337) deploy script for MissionEscrow ONLY.
/// @notice Refuses any non-local chainId. Deploys a local TestToken when ESCROW_TOKEN is unset.
contract DeployEscrowLocal is Script {
    error NonLocalChain(uint256 actual);

    function run() external {
        if (block.chainid != 31337) revert NonLocalChain(block.chainid);

        address escrowToken = vm.envOr("ESCROW_TOKEN", address(0));
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        uint256 feeCapBps = vm.envOr("FEE_CAP_BPS", uint256(500));
        require(feeCapBps <= 1000, "FEE_CAP_BPS exceeds 10%");

        vm.startBroadcast();
        address tokenForEscrow = escrowToken != address(0) ? escrowToken : address(new TestToken());
        MissionEscrow escrow = new MissionEscrow(tokenForEscrow, feeRecipient, uint16(feeCapBps));
        vm.stopBroadcast();

        console2.log("LOCAL ESCROW DEPLOY (chainId 31337)");
        console2.log("MissionEscrow:", address(escrow));
        console2.log("EscrowToken:", tokenForEscrow);
        console2.log("FeeRecipient:", feeRecipient);
        console2.log("FeeCapBps:", feeCapBps);
    }
}
