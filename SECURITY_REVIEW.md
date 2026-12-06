# Lorica Protocol — Pre-Mainnet Security Review

**Date:** 2026-07-19
**Scope:** All 7 contracts + interfaces + LoricanMath library + deploy script
**Reviewer:** Claude (Opus 4.8), solo review — NOT a substitute for a professional audit before scaling beyond the Founders Ring.

---

## CRITICAL

### C-1 — Yield over-distribution → gradual Core insolvency  ✅ FIXED
**File:** `src/libraries/LoricanMath.sol` (`calcYield`), `src/core/LoricanYieldManager.sol`

`calcYield` computed yield as `principal * (currentIndex - storedIndex) / RAY`.
Aave's `getReserveNormalizedIncome` returns a cumulative index that **starts at RAY (1e27) and only grows**. A supplier who deposits when the index is `I0` owns `scaledBalance = principal * RAY / I0` aTokens; their true accrued yield is:

```
trueYield = principal * (currentIndex - I0) / I0
```

The old formula divided by `RAY` instead of by `I0`. Since `I0 >= RAY` always, it **over-estimates yield by a factor of `I0 / RAY`.**

- The unit tests pass only because `MockAavePool` initializes the index to exactly `RAY` — every test deposits at index 1.0, where `/RAY` and `/I0` coincide. On mainnet the Base USDC Aave index is already **> 1.0** and rises over time, so the bug is live from day one and worsens.
- Effect: each checkpoint physically withdraws an inflated 60% (backstop+treasury) from Core's shared aToken pool and credits an inflated 40% premium-reserve liability. Core's real aToken balance grows at the *true* rate but is drained at the *inflated* rate, so `assets - liabilities` drifts negative. The shortfall lands on whoever withdraws last (loss of principal).
- Magnitude scales with `(I0/RAY - 1)`: small today (~a few %), unbounded over years.

**Fix applied:** Track each user's deposit-time index in `depositIndex[user]` (set once, never updated). Yield per interval = `principal * (currentIndex - lastIndex) / depositIndex`. Because the denominator is constant, the per-interval amounts telescope to exactly `principal * (finalIndex - depositIndex) / depositIndex` = true yield.

---

### C-2 — Yield indices not reset on withdrawal → spurious yield on re-deposit  ✅ FIXED
**File:** `src/core/LoricanYieldManager.sol` (`settlePremiumReserve`)

On `withdraw()`, Core cleared the position and zeroed `premiumReserve[user]`, but `userYieldIndex[user]` (and now `depositIndex[user]`) were left at their old values. Because `_checkpoint` only initializes when `userYieldIndex[user] == 0`, a later **re-deposit** (a supported flow — withdraw then deposit again) would skip initialization and, on its first checkpoint, compute yield across the *entire index gap that accumulated while the user held no position*. That inflates `premiumReserve` and physically drains the shared Core aToken pool (backstop/treasury shares) using other users' funds. Latent before this review; on the same code path as C-1.

**Fix applied:** `settlePremiumReserve` (the position-closing hook Core calls during withdraw) now zeroes `userYieldIndex[user]` and `depositIndex[user]` **before** its early return, so any future position re-initializes cleanly.

---

## MEDIUM

### M-1 — Oracle staleness threshold likely tighter than feed heartbeat  ✅ FIXED (made configurable)
**File:** `src/protection/LoricanClaimsEngine.sol`

`ORACLE_STALENESS_THRESHOLD` was a hard-coded `3600` (1 hour). Chainlink stablecoin feeds (USDC/USD) typically use a **24-hour heartbeat** with a 0.25% deviation trigger. A 1-hour staleness window can cause `reportDepeg` / `confirmDepeg` to revert as "price too stale" when the feed simply hasn't ticked recently. (During an actual depeg the price moves and the feed updates on deviation, so reads are usually fresh — but the tight window is fragile.)

**Fix applied:** Converted to a multisig-settable `oracleStalenessThreshold`. **Heartbeat CONFIRMED on-chain (2026-07):** queried 10 consecutive rounds of the Base mainnet USDC/USD feed (`0x7e860098F58bBFC8648a4311b374B1D669a2bc6B`) — every update was ~86,400s (24h) apart, price held within ~0.025% of peg (pure heartbeat cadence, no deviation triggers). Feed verified as "USDC / USD", 8 decimals. Default set to `93600` (26h = 24h heartbeat + 2h buffer). No further action required unless the feed is ever swapped.

---

## LOW / CLEANUP

### L-1 — Dead code in LoricanMath  ✅ FIXED
`rayMul` and `rayDiv` were defined but never used anywhere in `src/`. Removed.

### L-2 — `withdraw()` has no `whenNotPaused`  (ACCEPTED — no change)
`Core.withdraw()` is intentionally callable while paused so users can always exit. `emergencyWithdraw` drains to the multisig and also pauses; if it has already drained, `withdraw()` reverts on the balance check. This is a defensible "never trap user funds" choice. Documented, left as-is.

### L-3 — `hasClaimed` (permanent) vs `lastClaimedEventId` (per-event)  (DESIGN NOTE)
Once a position claims any event, `hasClaimed = true` blocks all future claims for that position (via `isEligibleForClaim`), so the per-event `lastClaimedEventId` check is effectively redundant — the model is one-claim-per-position-lifetime. Fine for the Founders Ring MVP. Revisit if multi-event coverage is ever desired.

### L-4 — `initialAdmin = tx.origin`  (ACCEPTED for direct EOA deploy)
Works because the deploy script runs directly from the deployer EOA. Would capture the wrong address if a contract ever deployed these via a factory/Safe. Keep deploying directly from the EOA, or switch to `msg.sender` if that ever changes.

---

## Verified OK (no action)
- Access control: `onlyMultisig` / `onlyAuthorized` / `initialAdmin` pattern is consistent; one-time setters (`setCore`, `setClaimsEngine`, Backstop `initialize`) prevent re-wiring.
- Reentrancy: all fund-moving externals are `nonReentrant`; underlying tokens (USDC/USDT, aTokens) have no transfer hooks; CEI ordering respected.
- Split rounding: `protocolShare = yield - userShare - backstopShare` absorbs all dust — no deficit from rounding.
- Overflow: Solidity 0.8 checked math; realistic magnitudes far from `uint256` limits.
- Sequencer uptime + grace-period checks present and correct for Base L2.
- MockPriceFeed / SequencerUptimeStub only deploy on non-mainnet (`chainid != 8453`) — absent from mainnet automatically.
