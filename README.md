# Lorica Protocol

Yield-funded USDC depeg protection, by Bluechip Labs LLC.

Members deposit USDC, which is supplied to Aave V3. The yield, not the principal, pays for protection:
40% to the member's own protection reserve, 40% to a shared backstop for their deposit-size tier ("Ring"),
20% to the protocol treasury. If Chainlink's USDC/USD price stays below $0.95 through a two-phase
report → confirm window (24h), members whose positions are at least 90 days old can claim from their own
reserve, then from their Ring's backstop. Payouts are parametric, not reimbursement of actual losses.

Lorica is **not insurance** and is not a licensed insurance product. It is experimental software with
**no independent professional audit yet**. See `TERMS_AND_RISK_DISCLOSURE.md` and `SECURITY_REVIEW.md`.

Website: https://loricaprotocol.com

## Status (December 2026)

| Network | Status |
| --- | --- |
| Base mainnet (8453) | Deployed Aug 5, 2026. Tested with the founder's own funds only; not yet open to the public (invite-only Founders Ring, max 10 members, $50K total cap). |
| Base Sepolia (84532) | Test and sandbox deployments (mock USDC and mock Aave for large-amount testing). |
| Arbitrum Sepolia (421614) | Deployed Dec 6, 2026 against the real Aave V3 testnet market and Circle testnet USDC (mock price feed for depeg demos). First deposit confirmed on-chain. Script and runbook: `script/DeployArbitrumSepolia.s.sol`, `DEPLOY_ARBITRUM_SEPOLIA.md`. |

### Arbitrum Sepolia contracts

| Contract | Address |
| --- | --- |
| LoricanRegistry | `0x40ef734e1450f8cf591bf0cddbf6afb8c3b2bd8c` |
| LoricanTreasury | `0xebef902f05196531eeaa631417fa8c91c0b8a2c0` |
| LoricanBackstop | `0xb790fa2ade756c5a489bbef4b99a5b89a5fcbb20` |
| LoricanYieldManager | `0x8fdc3402e6787c93cfdeb5fe46cc5748907d9987` |
| LoricanCore | `0xd778f46990a5a087f1cc0d8162758b5a8e174d47` |
| LoricanClaimsEngine | `0x71cd67b333ad5520a2fbd156da4dadfef4d99785` |
| MockPriceFeed (USDC/USD, testnet only) | `0x9664b0b4c5bc2fbcc34cc04f53c6c3426547e5e0` |

Explorer: https://sepolia.arbiscan.io/address/0xd778f46990a5a087f1cc0d8162758b5a8e174d47

### Base mainnet contracts

| Contract | Address |
| --- | --- |
| LoricanRegistry | `0x8ef2874696a29a772afc2858e62328d259f5590c` |
| LoricanTreasury | `0x080717d15090700543aab77f6c24218d0f52ff53` |
| LoricanBackstop | `0x8e80d5684f5e8bb9e041ad24d906b76274990c03` |
| LoricanYieldManager | `0xbd1347692e783c5efcade056e67b60490606e027` |
| LoricanCore | `0x983ff7291ac9dd9898e6702f2f0e19dca05e5326` |
| LoricanClaimsEngine | `0x181c591272b6d4de61de48342b7d02b167eab8e3` |

Admin is a 2-of-3 Safe multisig. The deployer's initial admin rights are revoked at the end of deployment.

## Architecture

| Contract | Role |
| --- | --- |
| `LoricanRegistry` | Founder whitelist, positions, Ring tiers ($1K / $5K / $15K), caps, 30-day withdrawal lock, 90-day claim eligibility |
| `LoricanCore` | Deposits, top-ups, withdrawals; supplies to Aave V3 |
| `LoricanYieldManager` | Tracks each position's Aave index and splits accrued yield 40/40/20 |
| `LoricanBackstop` | Isolated backstop balance per Ring tier per asset |
| `LoricanClaimsEngine` | Depeg report/confirm/resolve, claim waterfall (own reserve → Ring backstop), Chainlink price checks including L2 sequencer uptime and staleness |
| `LoricanTreasury` | Protocol share of yield |

## Build and test

Requires [Foundry](https://book.getfoundry.sh).

```bash
git clone --recurse-submodules https://github.com/Bluechip-Labs/lorica-protocol-arbitrum.git
cd lorica-protocol-arbitrum
forge build
forge test
```

### Known gaps

- No external audit yet; one is planned before opening to the public.
- `test/invariants/AccountingInvariant.t.sol` is a placeholder (its handler does nothing yet).
- The depeg payout path is tested against mock Aave, not yet against a fork of real Aave.
- `script/Deploy.s.sol` treats every chain except Base mainnet as a testnet (deploys mock feeds). It must
  be changed before any non-Base mainnet deployment.

## License

Business Source License 1.1 (`BUSL-1.1`), as declared in each source file.
