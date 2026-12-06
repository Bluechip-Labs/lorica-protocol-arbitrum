// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

library LoricanMath {
    uint256 internal constant RAY = 1e27;

    /// @dev Computes the principal-weighted "effective deposit index" after adding
    ///      `addAmount` (which enters at `currentIndex`) to a position of `oldPrincipal`
    ///      that entered at `oldIndex`. The result `r` preserves the combined Aave scaled
    ///      balance, i.e. it satisfies:
    ///
    ///        (oldPrincipal + addAmount) * RAY / r
    ///          == oldPrincipal * RAY / oldIndex  +  addAmount * RAY / currentIndex
    ///
    ///      Using `r` as the new depositIndex means future yield on the combined principal
    ///      accrues exactly as if the two tranches were tracked separately — the new funds
    ///      only earn from `currentIndex` forward, never retroactively. See calcYield.
    function blendDepositIndex(
        uint256 oldPrincipal,
        uint256 oldIndex,
        uint256 addAmount,
        uint256 currentIndex
    ) internal pure returns (uint256) {
        // Scaled balances (principal * RAY / index). Magnitudes are far below uint256 max:
        // principal <= ~1.5e10 (6-decimal), * RAY (1e27) = ~1.5e37 << 1.15e77.
        uint256 scaledOld = (oldPrincipal * RAY) / oldIndex;
        uint256 scaledAdd = (addAmount * RAY) / currentIndex;
        uint256 scaledTotal = scaledOld + scaledAdd;
        require(scaledTotal > 0, "Math: zero scaled balance");
        return ((oldPrincipal + addAmount) * RAY) / scaledTotal;
    }

    /// @dev Calculates yield accrued on a principal between two Aave normalized-income
    ///      indices, correctly accounting for the index in effect when the position
    ///      was opened.
    ///
    ///      Aave's normalized income is a cumulative index that starts at RAY (1e27)
    ///      and only grows. A supplier who deposited when the index was `depositIndex`
    ///      owns `scaledBalance = principal * RAY / depositIndex` aTokens, whose true
    ///      accrued value is `principal * (currentIndex - depositIndex) / depositIndex`.
    ///
    ///      Dividing by `depositIndex` (NOT by RAY) is what makes this exact. Because the
    ///      denominator is fixed for the life of the position, the per-interval amounts
    ///      telescope: summing `principal * (I_{k+1} - I_k) / depositIndex` across every
    ///      checkpoint equals `principal * (I_final - depositIndex) / depositIndex`, the
    ///      true total yield. `storedIndex` is the index at the last checkpoint.
    ///
    ///      principal is in 6-decimal stablecoin units; the result is in the same units.
    function calcYield(
        uint256 principal,
        uint256 currentIndex,
        uint256 storedIndex,
        uint256 depositIndex
    ) internal pure returns (uint256) {
        if (currentIndex <= storedIndex || depositIndex == 0) return 0;
        return (principal * (currentIndex - storedIndex)) / depositIndex;
    }
}
