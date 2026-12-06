// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {LoricanRegistry} from "../src/access/LoricanRegistry.sol";
import {LoricanTreasury} from "../src/core/LoricanTreasury.sol";
import {LoricanBackstop} from "../src/protection/LoricanBackstop.sol";
import {LoricanYieldManager} from "../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../src/protection/LoricanClaimsEngine.sol";
import {ERC20Mock} from "../test/mocks/ERC20Mock.sol";
import {MockAavePool} from "../test/mocks/MockAavePool.sol";
import {MockChainlinkFeed, MockSequencerFeed} from "../test/mocks/MockChainlinkFeed.sol";

/// @notice SANDBOX deployment — a self-contained rig for testing protocol logic at large
///         dollar amounts (Ring 2/3 transitions, the $15k position cap) WITHOUT real Aave or
///         real USDC. It wires the full protocol to mock USDC + a mock Aave pool so any amount
///         can be minted and yield can be simulated on demand.
///
///         NOT for production. Differs from Deploy.s.sol deliberately:
///           - Uses mintable mock USDC / mock Aave pool / mock Chainlink feed (no real Aave).
///           - multisig is set to the DEPLOYER wallet, so all admin is self-serve (no Gnosis Safe).
///           - Mints 50,000 mock USDC to the deployer and a large liquidity buffer to the pool.
///
///         Run with:
///           forge script script/DeploySandbox.s.sol --tc DeploySandbox \
///             --rpc-url base_sepolia --broadcast --slow
contract DeploySandbox is Script {
    uint256 constant MINT_TO_DEPLOYER = 50_000e6;   // 50k mock USDC for testing
    uint256 constant POOL_LIQUIDITY   = 1_000_000e6; // buffer so withdrawals never lack liquidity

    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console2.log("=== Lorica SANDBOX Deployment (mock Aave + mock USDC) ===");
        console2.log("Deployer / admin:", deployer);
        console2.log("Chain ID:", block.chainid);

        vm.startBroadcast(deployerKey);

        // ── Mocks ──────────────────────────────────────────────────────────────
        ERC20Mock usdc  = new ERC20Mock("USD Coin (Sandbox)", "sUSDC", 6);
        ERC20Mock aUsdc = new ERC20Mock("Aave USDC (Sandbox)", "asUSDC", 6);
        MockAavePool aave = new MockAavePool();
        aave.registerAsset(address(usdc), address(aUsdc));

        MockChainlinkFeed usdcFeed = new MockChainlinkFeed(100_000_000); // $1.00, 8 decimals
        MockSequencerFeed sequencerFeed = new MockSequencerFeed();       // reports "up"

        console2.log("Mock USDC:", address(usdc));
        console2.log("Mock aUSDC:", address(aUsdc));
        console2.log("Mock Aave Pool:", address(aave));
        console2.log("Mock USDC/USD feed:", address(usdcFeed));
        console2.log("Mock sequencer feed:", address(sequencerFeed));

        // ── Protocol (multisig = deployer for self-serve sandbox admin) ─────────
        address multisig = deployer;

        LoricanRegistry registry = new LoricanRegistry(multisig);
        LoricanTreasury treasury = new LoricanTreasury(multisig);
        LoricanBackstop backstop = new LoricanBackstop(multisig);
        LoricanYieldManager yieldManager = new LoricanYieldManager(
            address(aave), address(registry), address(backstop), address(treasury), multisig
        );
        LoricanCore core = new LoricanCore(
            address(aave), address(registry), address(yieldManager), multisig
        );
        LoricanClaimsEngine claimsEngine = new LoricanClaimsEngine(
            address(registry), address(yieldManager), address(backstop), address(sequencerFeed), multisig
        );

        // ── Wire-up (mirrors Deploy.s.sol) ──────────────────────────────────────
        registry.setAuthorizedCaller(address(core), true);
        registry.setAuthorizedCaller(address(claimsEngine), true);
        backstop.initialize(address(yieldManager), address(claimsEngine));
        yieldManager.setCore(address(core));
        yieldManager.setClaimsEngine(address(claimsEngine));
        yieldManager.setATokenMapping(address(usdc), address(aUsdc));
        core.setSupportedAsset(address(usdc), address(aUsdc), true);
        claimsEngine.setPriceFeed(address(usdc), address(usdcFeed));

        // Deployer is the first founder.
        registry.addFounder(deployer);

        // ── Fund ────────────────────────────────────────────────────────────────
        usdc.mint(deployer, MINT_TO_DEPLOYER);   // 50k for the tester
        usdc.mint(address(aave), POOL_LIQUIDITY); // liquidity so withdrawals always succeed

        // Lock down initial admin. multisig (== deployer) retains all admin powers, so the
        // deployer can still add founders / adjust delays / pause directly from their wallet.
        registry.revokeInitialAdmin();
        yieldManager.revokeInitialAdmin();
        core.revokeInitialAdmin();
        claimsEngine.revokeInitialAdmin();

        vm.stopBroadcast();

        // ── Summary ──────────────────────────────────────────────────────────────
        console2.log("\n=== SANDBOX Deployment Complete ===");
        console2.log("Deployer minted 50,000 sUSDC; pool seeded with 1,000,000 sUSDC.");
        console2.log("Frontend sandbox config addresses:");
        console2.log("  SANDBOX_USDC_ADDRESS=", address(usdc));
        console2.log("  SANDBOX_REGISTRY_ADDRESS=", address(registry));
        console2.log("  SANDBOX_YIELD_MANAGER_ADDRESS=", address(yieldManager));
        console2.log("  SANDBOX_CORE_ADDRESS=", address(core));
        console2.log("  SANDBOX_CLAIMS_ENGINE_ADDRESS=", address(claimsEngine));
        console2.log("  SANDBOX_MOCK_PRICE_FEED_ADDRESS=", address(usdcFeed));
        console2.log("  SANDBOX_MOCK_AAVE_POOL_ADDRESS=", address(aave));
        console2.log("\nTo simulate yield: call aave.setNormalizedIncome(usdc, newIndex) then");
        console2.log("aave.simulateYield(usdc, core, yieldAmount) - see notes in chat.");
    }
}
