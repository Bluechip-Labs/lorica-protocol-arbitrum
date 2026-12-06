// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {LoricanRegistry} from "../src/access/LoricanRegistry.sol";
import {LoricanTreasury} from "../src/core/LoricanTreasury.sol";
import {LoricanBackstop} from "../src/protection/LoricanBackstop.sol";
import {LoricanYieldManager} from "../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../src/protection/LoricanClaimsEngine.sol";

/// @dev Testnet-only mock price feed. Mimics AggregatorV3Interface with a settable price.
///      Deployed on non-mainnet chains only so depeg flow can be tested without waiting
///      for a real Chainlink USDC/USD deviation.
contract MockPriceFeed {
    int256 public price = 100_000_000; // $1.00 in 8 decimals
    address public owner;

    constructor() { owner = tx.origin; }

    function setPrice(int256 _price) external {
        require(msg.sender == owner, "MockFeed: not owner");
        price = _price;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (1, price, block.timestamp, block.timestamp, 1);
    }
}

/// @dev Testnet-only stub: always reports the L2 sequencer as up.
///      Chainlink does not deploy sequencer uptime feeds on testnets.
///      On mainnet (chainid 8453) this is never deployed — the real feed is used.
contract SequencerUptimeStub {
    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (
            1,
            0,                        // 0 = sequencer up
            block.timestamp - 2 hours, // started well before grace period
            block.timestamp,
            1
        );
    }
}

/// @notice Deployment script following the 9-step initialization order from the spec.
///         Run with: forge script script/Deploy.s.sol --rpc-url base --broadcast --verify
///
///         Required env vars (copy .env.example → .env and fill):
///           DEPLOYER_PRIVATE_KEY, MULTISIG_ADDRESS,
///           USDC_ADDRESS, AAVE_POOL_ADDRESS, AUSDC_ADDRESS,
///           CHAINLINK_USDC_USD_FEED, CHAINLINK_SEQUENCER_FEED
///
///         Note: USDT excluded — not listed on Aave V3 Base.
contract Deploy is Script {
    uint256 constant BASE_MAINNET = 8453;

    // ─── Addresses (set via env) ───────────────────────────────────────────────

    address multisig          = vm.envAddress("MULTISIG_ADDRESS");
    address usdc              = vm.envAddress("USDC_ADDRESS");
    address aavePool          = vm.envAddress("AAVE_POOL_ADDRESS");
    address aUsdc             = vm.envAddress("AUSDC_ADDRESS");
    address usdcFeedEnv       = vm.envAddress("CHAINLINK_USDC_USD_FEED");

    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console2.log("=== Lorica Protocol Deployment ===");
        console2.log("Deployer:", deployer);
        console2.log("Multisig:", multisig);
        console2.log("Chain ID:", block.chainid);

        vm.startBroadcast(deployerKey);

        // Step 1a: Resolve USDC price feed.
        // On mainnet use the real Chainlink feed; on testnets deploy a mock so
        // depeg scenarios can be triggered by calling setPrice() directly.
        address usdcFeed;
        if (block.chainid == BASE_MAINNET) {
            usdcFeed = usdcFeedEnv;
            console2.log("USDC feed (mainnet):", usdcFeed);
        } else {
            MockPriceFeed mockFeed = new MockPriceFeed();
            usdcFeed = address(mockFeed);
            console2.log("USDC feed (testnet mock):", usdcFeed);
            console2.log("  -> Call setPrice(94999999) on this address to simulate depeg");
        }

        // Step 1b: Resolve sequencer feed.
        // On mainnet use the real Chainlink feed; on testnets deploy a stub
        // because Chainlink does not provide sequencer uptime feeds on testnets.
        address sequencerFeed;
        if (block.chainid == BASE_MAINNET) {
            sequencerFeed = vm.envAddress("CHAINLINK_SEQUENCER_FEED");
            console2.log("Sequencer feed (mainnet):", sequencerFeed);
        } else {
            sequencerFeed = address(new SequencerUptimeStub());
            console2.log("Sequencer feed (testnet stub):", sequencerFeed);
        }

        // Step 2: Registry
        LoricanRegistry registry = new LoricanRegistry(multisig);
        console2.log("LoricanRegistry:", address(registry));

        // Step 3: Treasury
        LoricanTreasury treasury = new LoricanTreasury(multisig);
        console2.log("LoricanTreasury:", address(treasury));

        // Step 4: Backstop
        LoricanBackstop backstop = new LoricanBackstop(multisig);
        console2.log("LoricanBackstop:", address(backstop));

        // Step 5: YieldManager
        LoricanYieldManager yieldManager = new LoricanYieldManager(
            aavePool,
            address(registry),
            address(backstop),
            address(treasury),
            multisig
        );
        console2.log("LoricanYieldManager:", address(yieldManager));

        // Step 6: Core
        LoricanCore core = new LoricanCore(
            aavePool,
            address(registry),
            address(yieldManager),
            multisig
        );
        console2.log("LoricanCore:", address(core));

        // Step 7: ClaimsEngine
        LoricanClaimsEngine claimsEngine = new LoricanClaimsEngine(
            address(registry),
            address(yieldManager),
            address(backstop),
            sequencerFeed,
            multisig
        );
        console2.log("LoricanClaimsEngine:", address(claimsEngine));

        // ─── Wire-up (all called by deployer before ownership transfer) ────────

        // Registry: authorize Core and ClaimsEngine for position management.
        registry.setAuthorizedCaller(address(core), true);
        registry.setAuthorizedCaller(address(claimsEngine), true);

        // Backstop: set YieldManager and ClaimsEngine.
        backstop.initialize(address(yieldManager), address(claimsEngine));

        // YieldManager: set Core and ClaimsEngine.
        yieldManager.setCore(address(core));
        yieldManager.setClaimsEngine(address(claimsEngine));

        // YieldManager: register aToken mapping (USDC only).
        yieldManager.setATokenMapping(usdc, aUsdc);

        // Core: register USDC as the sole supported asset.
        core.setSupportedAsset(usdc, aUsdc, true);

        // ClaimsEngine: register USDC price feed.
        claimsEngine.setPriceFeed(usdc, usdcFeed);

        // Step 9: Transfer control to multisig.
        // (For Founders Ring, multisig is the permanent admin — no Ownable transfer needed
        //  since all contracts use multisig address directly, not OZ Ownable.)

        // Add deployer as first founder (the protocol owner testing solo first).
        registry.addFounder(deployer);
        console2.log("Founder added:", deployer);

        // Lock down deployer admin access — multisig is now the sole admin.
        registry.revokeInitialAdmin();
        yieldManager.revokeInitialAdmin();
        core.revokeInitialAdmin();
        claimsEngine.revokeInitialAdmin();

        vm.stopBroadcast();

        // ─── Summary ──────────────────────────────────────────────────────────

        console2.log("\n=== Deployment Complete ===");
        console2.log("Update .env with these deployed addresses:");
        console2.log("  REGISTRY_ADDRESS=", address(registry));
        console2.log("  TREASURY_ADDRESS=", address(treasury));
        console2.log("  BACKSTOP_ADDRESS=", address(backstop));
        console2.log("  YIELD_MANAGER_ADDRESS=", address(yieldManager));
        console2.log("  CORE_ADDRESS=", address(core));
        console2.log("  CLAIMS_ENGINE_ADDRESS=", address(claimsEngine));
        if (block.chainid != BASE_MAINNET) {
            console2.log("  MOCK_PRICE_FEED_ADDRESS=", usdcFeed);
        }
        console2.log("\nRun VerifyAuthorization.s.sol next to confirm all wiring.");
    }
}
