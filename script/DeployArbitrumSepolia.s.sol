// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {LoricanRegistry} from "../src/access/LoricanRegistry.sol";
import {LoricanTreasury} from "../src/core/LoricanTreasury.sol";
import {LoricanBackstop} from "../src/protection/LoricanBackstop.sol";
import {LoricanYieldManager} from "../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../src/protection/LoricanClaimsEngine.sol";
import {MockPriceFeed, SequencerUptimeStub} from "./Deploy.s.sol";

interface IAavePoolConfig {
    struct ReserveConfigurationMap {
        uint256 data;
    }

    function getConfiguration(address asset) external view returns (ReserveConfigurationMap memory);
}

interface IATokenView {
    function UNDERLYING_ASSET_ADDRESS() external view returns (address);
    function POOL() external view returns (address);
}

/// @notice Arbitrum Sepolia (chain 421614) deployment of the full Lorica protocol against the
///         real Aave V3 testnet market. TESTNET ONLY: refuses to run on any other chain.
///
///         Differences from Deploy.s.sol (Base mainnet):
///           - Aave/USDC addresses are pinned below (from bgd-labs/aave-address-book,
///             AaveV3ArbitrumSepolia) and checked on-chain before anything is deployed.
///           - USDC/USD feed is a settable MockPriceFeed so the depeg flow can be demonstrated.
///           - Sequencer feed is a stub that always reports "up" (no Chainlink uptime feed on
///             testnets).
///           - Admin defaults to the deployer wallet. Set TESTNET_ADMIN to an Arbitrum Sepolia
///             Safe instead if you want multisig admin; the script rejects an admin address
///             that has no code on this chain (unless it is the deployer), so a Base-only Safe
///             address cannot accidentally brick admin control.
///           - Sender comes from --account / --sender (Foundry keystore), not a raw key in .env.
///
///         Simulate (no transactions sent):
///           forge script script/DeployArbitrumSepolia.s.sol --tc DeployArbitrumSepolia \
///             --rpc-url arbitrum_sepolia --account lorica-testnet --sender <DEPLOYER_ADDRESS>
///         Broadcast + verify: add  --broadcast --slow --verify
contract DeployArbitrumSepolia is Script {
    uint256 constant ARBITRUM_SEPOLIA = 421614;

    // Aave V3 Arbitrum Sepolia market (bgd-labs/aave-address-book: AaveV3ArbitrumSepolia).
    address constant AAVE_POOL = 0xBfC91D59fdAA134A4ED45f7B584cAf96D7792Eff;
    address constant USDC      = 0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d; // USDC_UNDERLYING
    address constant AUSDC     = 0x460b97BD498E1157530AEb3086301d5225b91216; // USDC_A_TOKEN

    // ReserveConfiguration bit layout (aave-v3-core ReserveConfiguration.sol).
    uint256 constant IS_ACTIVE_BIT = 56;
    uint256 constant IS_FROZEN_BIT = 57;
    uint256 constant IS_PAUSED_BIT = 60;
    uint256 constant SUPPLY_CAP_START_BIT = 116;
    uint256 constant SUPPLY_CAP_MASK = 0xFFFFFFFFF; // 36 bits

    function run() external {
        require(block.chainid == ARBITRUM_SEPOLIA, "Wrong chain: this script is Arbitrum Sepolia only");

        address deployer = msg.sender;
        address admin = vm.envOr("TESTNET_ADMIN", deployer);

        console2.log("=== Lorica Protocol: Arbitrum Sepolia Deployment ===");
        console2.log("Chain ID:", block.chainid);
        console2.log("Deployer:", deployer);
        console2.log("Admin:   ", admin);

        _preflight(deployer, admin);

        vm.startBroadcast();

        MockPriceFeed usdcFeed = new MockPriceFeed();
        SequencerUptimeStub sequencerFeed = new SequencerUptimeStub();

        LoricanRegistry registry = new LoricanRegistry(admin);
        LoricanTreasury treasury = new LoricanTreasury(admin);
        LoricanBackstop backstop = new LoricanBackstop(admin);
        LoricanYieldManager yieldManager = new LoricanYieldManager(
            AAVE_POOL, address(registry), address(backstop), address(treasury), admin
        );
        LoricanCore core = new LoricanCore(AAVE_POOL, address(registry), address(yieldManager), admin);
        LoricanClaimsEngine claimsEngine = new LoricanClaimsEngine(
            address(registry), address(yieldManager), address(backstop), address(sequencerFeed), admin
        );

        // Wire-up: identical order to Deploy.s.sol.
        registry.setAuthorizedCaller(address(core), true);
        registry.setAuthorizedCaller(address(claimsEngine), true);
        backstop.initialize(address(yieldManager), address(claimsEngine));
        yieldManager.setCore(address(core));
        yieldManager.setClaimsEngine(address(claimsEngine));
        yieldManager.setATokenMapping(USDC, AUSDC);
        core.setSupportedAsset(USDC, AUSDC, true);
        claimsEngine.setPriceFeed(USDC, address(usdcFeed));
        registry.addFounder(deployer);

        registry.revokeInitialAdmin();
        yieldManager.revokeInitialAdmin();
        core.revokeInitialAdmin();
        claimsEngine.revokeInitialAdmin();

        vm.stopBroadcast();

        _postflight(registry, yieldManager, core, claimsEngine, address(usdcFeed), deployer);

        console2.log("\n=== Deployment Complete (Arbitrum Sepolia) ===");
        console2.log("  REGISTRY_ADDRESS=", address(registry));
        console2.log("  TREASURY_ADDRESS=", address(treasury));
        console2.log("  BACKSTOP_ADDRESS=", address(backstop));
        console2.log("  YIELD_MANAGER_ADDRESS=", address(yieldManager));
        console2.log("  CORE_ADDRESS=", address(core));
        console2.log("  CLAIMS_ENGINE_ADDRESS=", address(claimsEngine));
        console2.log("  MOCK_PRICE_FEED_ADDRESS=", address(usdcFeed));
        console2.log("  SEQUENCER_STUB_ADDRESS=", address(sequencerFeed));
        console2.log("USDC (Circle testnet):", USDC);
        console2.log("Get test USDC at https://faucet.circle.com (select Arbitrum Sepolia).");
    }

    /// @dev Fails the simulation before any transaction is sent if the pinned Aave addresses
    ///      are wrong, the USDC reserve cannot accept supply, or the admin would be unusable.
    function _preflight(address deployer, address admin) internal view {
        require(AAVE_POOL.code.length > 0, "Preflight: Aave pool has no code");
        require(USDC.code.length > 0, "Preflight: USDC has no code");
        require(AUSDC.code.length > 0, "Preflight: aUSDC has no code");
        require(IATokenView(AUSDC).UNDERLYING_ASSET_ADDRESS() == USDC, "Preflight: aUSDC underlying != USDC");
        require(IATokenView(AUSDC).POOL() == AAVE_POOL, "Preflight: aUSDC pool != Aave pool");

        uint256 cfg = IAavePoolConfig(AAVE_POOL).getConfiguration(USDC).data;
        require((cfg >> IS_ACTIVE_BIT) & 1 == 1, "Preflight: USDC reserve not active");
        require((cfg >> IS_FROZEN_BIT) & 1 == 0, "Preflight: USDC reserve frozen");
        require((cfg >> IS_PAUSED_BIT) & 1 == 0, "Preflight: USDC reserve paused");
        uint256 supplyCap = (cfg >> SUPPLY_CAP_START_BIT) & SUPPLY_CAP_MASK;
        console2.log("Aave USDC supply cap (whole tokens, 0 = none):", supplyCap);

        require(
            admin == deployer || admin.code.length > 0,
            "Preflight: TESTNET_ADMIN has no code on this chain (a Base Safe address is not a Safe here)"
        );
        require(deployer.balance > 0, "Preflight: deployer has no Arbitrum Sepolia ETH");
        console2.log("Preflight OK");
    }

    function _postflight(
        LoricanRegistry registry,
        LoricanYieldManager yieldManager,
        LoricanCore core,
        LoricanClaimsEngine claimsEngine,
        address usdcFeed,
        address deployer
    ) internal view {
        require(registry.isFounder(deployer), "Postflight: deployer not founder");
        require(core.supportedAssets(USDC), "Postflight: USDC not supported");
        require(core.depositsEnabled(), "Postflight: deposits disabled");
        require(claimsEngine.priceFeeds(USDC) == usdcFeed, "Postflight: price feed not set");
        require(yieldManager.aTokenMapping(USDC) == AUSDC && core.aTokenMapping(USDC) == AUSDC, "Postflight: aToken mapping wrong");
        console2.log("Postflight OK");
    }
}
