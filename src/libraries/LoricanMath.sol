// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

library LoricanMath {
    uint256 internal constant RAY = 1e27;
    uint256 internal constant WAD = 1e18;
    uint256 internal constant HALF_RAY = RAY / 2;

    /// @dev Multiplies two ray values, rounding half up.
    function rayMul(uint256 a, uint256 b) internal pure returns (uint256) {
        if (a == 0 || b == 0) return 0;
        return (a * b + HALF_RAY) / RAY;
    }

    /// @dev Divides two ray values, rounding half up.
    function rayDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        uint256 halfB = b / 2;
        return (a * RAY + halfB) / b;
    }

    /// @dev Calculates yield accrued between two normalized income indices.
    ///      principal is in 6-decimal stablecoin units.
    ///      Returns yield in the same 6-decimal units.
    function calcYield(uint256 principal, uint256 currentIndex, uint256 storedIndex)
        internal
        pure
        returns (uint256)
    {
        if (currentIndex <= storedIndex) return 0;
        // (currentIndex - storedIndex) / RAY * principal
        // Rearranged to avoid precision loss: principal * delta / RAY
        return (principal * (currentIndex - storedIndex)) / RAY;
    }
}
