// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Minimal mock for AggregatorV3Interface. Allows manual price/staleness control.
contract MockChainlinkFeed {
    int256 public price;
    uint256 public updatedAt;
    uint80 public roundId;

    constructor(int256 _price) {
        price = _price;
        updatedAt = block.timestamp;
        roundId = 1;
    }

    function setPrice(int256 _price) external {
        price = _price;
        updatedAt = block.timestamp;
        roundId++;
    }

    function setUpdatedAt(uint256 _updatedAt) external {
        updatedAt = _updatedAt;
    }

    function latestRoundData()
        external
        view
        returns (
            uint80 roundId_,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt_,
            uint80 answeredInRound
        )
    {
        return (roundId, price, updatedAt, updatedAt, roundId);
    }
}

/// @dev Mock for the L2 sequencer uptime feed. 0 = up, 1 = down.
contract MockSequencerFeed {
    int256 public answer;       // 0 = up, 1 = down
    uint256 public startedAt;   // when sequencer last came up

    constructor() {
        answer = 0;
        startedAt = block.timestamp - 2 hours; // up for 2 hours by default
    }

    function setDown() external {
        answer = 1;
        startedAt = block.timestamp;
    }

    function setUp(uint256 _startedAt) external {
        answer = 0;
        startedAt = _startedAt;
    }

    function latestRoundData()
        external
        view
        returns (
            uint80,
            int256,
            uint256 startedAt_,
            uint256,
            uint80
        )
    {
        return (1, answer, startedAt, block.timestamp, 1);
    }
}
