// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanClaimsEngine} from "../../src/protection/LoricanClaimsEngine.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";
import {LoricanBackstop} from "../../src/protection/LoricanBackstop.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockChainlinkFeed, MockSequencerFeed} from "../mocks/MockChainlinkFeed.sol";

/// @dev Minimal stub implementing only the YieldManager functions ClaimsEngine calls.
contract StubYieldManager {
    mapping(address => uint256) public premiumReserves;

    function checkpoint(address) external {}

    function getPremiumReserve(address user) external view returns (uint256) {
        return premiumReserves[user];
    }

    function debitPremiumReserve(address user, uint256 amount, address) external {
        premiumReserves[user] -= amount;
        // Token transfer omitted in stub — integration tests cover the real transfer path.
    }

    function setReserve(address user, uint256 amount) external {
        premiumReserves[user] = amount;
    }
}

contract LoricanClaimsEngineTest is Test {
    LoricanClaimsEngine ce;
    LoricanRegistry registry;
    LoricanBackstop backstop;
    StubYieldManager ym;

    ERC20Mock usdc;
    MockChainlinkFeed usdcFeed;
    MockSequencerFeed sequencerFeed;

    address multisig = makeAddr("multisig");
    address alice    = makeAddr("alice");
    address core     = makeAddr("core");

    int256 constant HEALTHY_PRICE = 100_000_000; // $1.00
    int256 constant DEPEG_PRICE   = 80_000_000;  // $0.80

    function setUp() public {
        // Warp past zero so MockSequencerFeed's (block.timestamp - 2 hours) doesn't underflow.
        vm.warp(10 hours);

        usdc = new ERC20Mock("USD Coin", "USDC", 6);
        usdcFeed = new MockChainlinkFeed(HEALTHY_PRICE);
        sequencerFeed = new MockSequencerFeed();

        registry = new LoricanRegistry(multisig);
        backstop = new LoricanBackstop(multisig);
        ym = new StubYieldManager();

        ce = new LoricanClaimsEngine(
            address(registry),
            address(ym),
            address(backstop),
            address(sequencerFeed),
            multisig
        );

        vm.startPrank(multisig);
        registry.setAuthorizedCaller(core, true);
        registry.setAuthorizedCaller(address(ce), true);
        backstop.initialize(makeAddr("ymReal"), address(ce));
        ce.setPriceFeed(address(usdc), address(usdcFeed));
        registry.addFounder(alice);
        vm.stopPrank();

        // Alice has an active position.
        vm.prank(core);
        registry.registerPosition(alice, address(usdc), 3_000e6);
    }

    // ─── reportDepeg ──────────────────────────────────────────────────────────

    function test_reportDepeg_belowThreshold() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));
        assertEq(ce.currentEventId(), 1);

        LoricanClaimsEngine.DepegEvent memory ev = ce.getDepegEvent(1);
        assertEq(ev.asset, address(usdc));
        assertFalse(ev.active);
        assertFalse(ev.resolved);
    }

    function test_reportDepeg_revertAboveThreshold() public {
        vm.expectRevert("CE: price above threshold");
        ce.reportDepeg(address(usdc));
    }

    function test_reportDepeg_revertDuplicatePending() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));
        vm.expectRevert("CE: report already pending");
        ce.reportDepeg(address(usdc));
    }

    // ─── confirmDepeg ─────────────────────────────────────────────────────────

    function test_confirmDepeg_success() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));

        vm.warp(block.timestamp + 25 hours);
        usdcFeed.setPrice(DEPEG_PRICE); // refresh updatedAt after warp
        ce.confirmDepeg(1);

        LoricanClaimsEngine.DepegEvent memory ev = ce.getDepegEvent(1);
        assertTrue(ev.active);
        assertEq(ev.priceAtConfirmation, DEPEG_PRICE);
    }

    function test_confirmDepeg_priceRecovered() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));

        vm.warp(block.timestamp + 25 hours);
        // Price recovers before confirmation.
        usdcFeed.setPrice(HEALTHY_PRICE);
        ce.confirmDepeg(1);

        LoricanClaimsEngine.DepegEvent memory ev = ce.getDepegEvent(1);
        assertFalse(ev.active);
        assertTrue(ev.resolved);
    }

    function test_confirmDepeg_revertTooEarly() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));

        vm.warp(block.timestamp + 23 hours);
        vm.expectRevert("CE: confirmation delay not elapsed");
        ce.confirmDepeg(1);
    }

    // ─── Oracle Safety ────────────────────────────────────────────────────────

    function test_reportDepeg_revertSequencerDown() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        sequencerFeed.setDown();
        vm.expectRevert("CE: L2 sequencer is down");
        ce.reportDepeg(address(usdc));
    }

    function test_reportDepeg_revertGracePeriod() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        // Sequencer just restarted — within grace period.
        sequencerFeed.setUp(block.timestamp - 30 minutes);
        vm.expectRevert("CE: sequencer grace period");
        ce.reportDepeg(address(usdc));
    }

    function test_reportDepeg_revertStalePrice() public {
        // Advance well past the staleness window so the subtraction below can't underflow.
        vm.warp(block.timestamp + 60 hours);
        usdcFeed.setPrice(DEPEG_PRICE);
        // Comfortably older than the default oracleStalenessThreshold (26h); reject as stale.
        usdcFeed.setUpdatedAt(block.timestamp - 48 hours);
        vm.expectRevert("CE: price too stale");
        ce.reportDepeg(address(usdc));
    }

    // ─── submitClaim ──────────────────────────────────────────────────────────

    function test_submitClaim_fromReserveOnly() public {
        // Confirm depeg.
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));
        vm.warp(block.timestamp + 25 hours);
        usdcFeed.setPrice(DEPEG_PRICE); // refresh after warp
        ce.confirmDepeg(1);

        // Fast-forward past eligibility window.
        vm.warp(block.timestamp + 90 days);

        // Give alice a premium reserve large enough to cover the claim.
        // Expected claim: 3000e6 * 20% = 600e6
        ym.setReserve(alice, 600e6);

        // For this test, debitPremiumReserve is stubbed and we check events only.
        // Full integration test will verify token transfer.
        vm.prank(alice);
        ce.submitClaim(1);

        assertEq(ce.lastClaimedEventId(alice), 1);
    }

    function test_submitClaim_revertNotEligible() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));
        vm.warp(block.timestamp + 25 hours);
        usdcFeed.setPrice(DEPEG_PRICE); // refresh after warp
        ce.confirmDepeg(1);

        // Only 1 day elapsed — not 90 days.
        vm.prank(alice);
        vm.expectRevert("CE: not eligible");
        ce.submitClaim(1);
    }

    function test_submitClaim_revertDoubleClaimSameEvent() public {
        usdcFeed.setPrice(DEPEG_PRICE);
        ce.reportDepeg(address(usdc));
        vm.warp(block.timestamp + 25 hours);
        usdcFeed.setPrice(DEPEG_PRICE); // refresh after warp
        ce.confirmDepeg(1);
        vm.warp(block.timestamp + 90 days);

        ym.setReserve(alice, 1_000e6);

        vm.prank(alice);
        ce.submitClaim(1);

        vm.prank(alice);
        vm.expectRevert("CE: already claimed this event");
        ce.submitClaim(1);
    }
}
