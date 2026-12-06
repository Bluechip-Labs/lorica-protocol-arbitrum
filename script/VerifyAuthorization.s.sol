// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {LoricanRegistry} from "../src/access/LoricanRegistry.sol";
import {LoricanBackstop} from "../src/protection/LoricanBackstop.sol";
import {LoricanYieldManager} from "../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../src/protection/LoricanClaimsEngine.sol";

/// @notice Post-deployment verification script. Run after Deploy.s.sol.
///         Checks every cross-contract authorization mapping.
///         forge script script/VerifyAuthorization.s.sol --rpc-url base
contract VerifyAuthorization is Script {
    function run() external view {
        address registryAddr     = vm.envAddress("REGISTRY_ADDRESS");
        address backstopAddr     = vm.envAddress("BACKSTOP_ADDRESS");
        address yieldManagerAddr = vm.envAddress("YIELD_MANAGER_ADDRESS");
        address coreAddr         = vm.envAddress("CORE_ADDRESS");
        address claimsEngineAddr = vm.envAddress("CLAIMS_ENGINE_ADDRESS");
        address multisig         = vm.envAddress("MULTISIG_ADDRESS");
        address usdc             = vm.envAddress("USDC_ADDRESS");

        LoricanRegistry registry       = LoricanRegistry(registryAddr);
        LoricanBackstop backstop       = LoricanBackstop(backstopAddr);
        LoricanYieldManager ym         = LoricanYieldManager(yieldManagerAddr);
        LoricanCore core               = LoricanCore(coreAddr);
        LoricanClaimsEngine ce         = LoricanClaimsEngine(claimsEngineAddr);

        bool allOk = true;

        allOk = _check("Registry: multisig set", registry.multisig() == multisig) && allOk;
        allOk = _check("Registry: Core authorized", registry.authorizedCallers(coreAddr)) && allOk;
        allOk = _check("Registry: ClaimsEngine authorized", registry.authorizedCallers(claimsEngineAddr)) && allOk;

        allOk = _check("Backstop: yieldManager set", backstop.yieldManager() == yieldManagerAddr) && allOk;
        allOk = _check("Backstop: claimsEngine set", backstop.claimsEngine() == claimsEngineAddr) && allOk;

        allOk = _check("YM: core set", ym.core() == coreAddr) && allOk;
        allOk = _check("YM: claimsEngine set", ym.claimsEngine() == claimsEngineAddr) && allOk;
        allOk = _check("YM: aToken USDC mapped", ym.aTokenMapping(usdc) != address(0)) && allOk;

        allOk = _check("Core: USDC supported", core.supportedAssets(usdc)) && allOk;
        allOk = _check("Core: depositsEnabled", core.depositsEnabled()) && allOk;

        allOk = _check("CE: USDC feed set", ce.priceFeeds(usdc) != address(0)) && allOk;

        if (allOk) {
            console2.log("\n[PASS] All authorization checks passed.");
        } else {
            console2.log("\n[FAIL] One or more checks failed - review above.");
        }
    }

    function _check(string memory label, bool condition) internal pure returns (bool) {
        if (condition) {
            console2.log("[OK]  ", label);
        } else {
            console2.log("[FAIL]", label);
        }
        return condition;
    }
}
