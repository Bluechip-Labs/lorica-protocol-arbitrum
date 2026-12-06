// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";

interface IMockPriceFeed {
    function setPrice(int256 _price) external;
    function price() external view returns (int256);
}

/// @notice One-shot script to push the testnet MockPriceFeed to any price.
///
/// Usage:
///   Depeg (below $0.95):
///     forge script script/SetMockPrice.s.sol --sig "run(int256)" 94000000 \
///       --rpc-url base_sepolia --broadcast
///
///   Recovery (back to $1.00):
///     forge script script/SetMockPrice.s.sol --sig "run(int256)" 100000000 \
///       --rpc-url base_sepolia --broadcast
///
/// Price format: Chainlink 8-decimal integer.
///   $1.00 = 100_000_000
///   $0.95 = 95_000_000   (threshold — must be strictly below this to trigger)
///   $0.94 = 94_000_000   (safe depeg test value)
///   $0.80 = 80_000_000
contract SetMockPrice is Script {
    function run(int256 newPrice) external {
        address feedAddr = vm.envAddress("MOCK_PRICE_FEED_ADDRESS");
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");

        console2.log("MockPriceFeed:", feedAddr);
        console2.log("Setting price to:", newPrice);

        vm.startBroadcast(deployerKey);
        IMockPriceFeed(feedAddr).setPrice(newPrice);
        vm.stopBroadcast();

        console2.log("Done. Current price:", IMockPriceFeed(feedAddr).price());
    }
}
