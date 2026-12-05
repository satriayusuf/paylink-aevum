// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {PayLink} from "../src/PayLink.sol";
import {IERC20} from "../src/PayLink.sol";

/// @notice Deploy PayLink to Aevum testnet (chain 44005).
/// @dev Usage (needs a funded test wallet + working RPC):
///      TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483 \
///      forge script contracts/script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
///        --account aevum-deployer --sender <addr> --broadcast --legacy
///      TUSD8 defaults to the real tUSD8 on Aevum when unset.
contract Deploy is Script {
    address internal constant AEVUM_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (PayLink paylink) {
        address tokenAddr = vm.envOr("TUSD8", AEVUM_TUSD8);
        vm.startBroadcast();
        paylink = new PayLink(IERC20(tokenAddr));
        vm.stopBroadcast();

        console.log("PayLink deployed at:", address(paylink));
        console.log("token (tUSD8):", tokenAddr);
        console.log("explorer:", string.concat("https://explorer-test.qday.info/address/", vm.toString(address(paylink))));
    }
}
