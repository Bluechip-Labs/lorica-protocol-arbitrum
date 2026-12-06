# Lorica on Arbitrum Sepolia — deploy runbook

Testnet only (chain 421614). Uses the real Aave V3 Arbitrum Sepolia market and Circle's testnet USDC,
with a settable mock USDC/USD price feed so the depeg flow can be demonstrated.

Commands are PowerShell (Foundry on Windows). Run from the `lorica-protocol` folder.

## 1. Fresh testnet deployer key (do not reuse the Base deployer key)

```powershell
cast wallet new                                   # prints a new address + private key
cast wallet import lorica-testnet --interactive   # paste that private key, choose a password
cast wallet address --account lorica-testnet      # note this address = DEPLOYER
```

The key now lives in Foundry's encrypted keystore, not in `.env`. Clear the terminal afterwards.

## 2. Fund the deployer

Get Arbitrum Sepolia ETH from a faucet listed at
https://docs.arbitrum.io/for-devs/dev-tools-and-resources/chain-info (deploy costs well under 0.01 ETH
at testnet gas prices, but grab a little extra for the demo transactions).

## 3. Point Foundry at Arbitrum Sepolia

```powershell
$env:ARBITRUM_SEPOLIA_RPC_URL = "https://sepolia-rollup.arbitrum.io/rpc"   # or your Alchemy Arbitrum Sepolia URL
$DEPLOYER = "0xYOUR_DEPLOYER_ADDRESS"
```

Optional: `$env:TESTNET_ADMIN = "0x..."` to make an **Arbitrum Sepolia** Safe the admin. Leave it unset to
use the deployer as admin. The script refuses an admin address with no code on this chain, so your Base
Safe address (0xDF73…bF3B) cannot be used by mistake.

## 4. Simulate first (sends nothing)

```powershell
forge script script/DeployArbitrumSepolia.s.sol --tc DeployArbitrumSepolia `
  --rpc-url arbitrum_sepolia --account lorica-testnet --sender $DEPLOYER
```

You must see `Chain ID: 421614`, `Preflight OK` and `Postflight OK`. Preflight checks on-chain that the
pinned aUSDC belongs to the pinned Aave pool and USDC, and that the USDC reserve is active, not frozen
and not paused. If any preflight line fails, stop: the Aave testnet market has changed.

## 5. Deploy and verify

```powershell
forge script script/DeployArbitrumSepolia.s.sol --tc DeployArbitrumSepolia `
  --rpc-url arbitrum_sepolia --account lorica-testnet --sender $DEPLOYER `
  --broadcast --slow --verify
```

Copy the printed addresses. If `--verify` fails (Etherscan V2 key/plan), the deployment is still fine;
verify later with `forge verify-contract`.

## 6. Smoke test: a real deposit into Aave through Lorica

Get test USDC at https://faucet.circle.com (Arbitrum Sepolia). Then (5 USDC = 5000000):

```powershell
$USDC = "0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d"
$CORE = "0x...CORE_ADDRESS"
cast send $USDC "approve(address,uint256)" $CORE 5000000 --account lorica-testnet --rpc-url arbitrum_sepolia
cast send $CORE "deposit(address,uint256)" $USDC 5000000 --account lorica-testnet --rpc-url arbitrum_sepolia
```

## 7. Depeg demo (report phase)

```powershell
$MOCK = "0x...MOCK_PRICE_FEED_ADDRESS"
$CE   = "0x...CLAIMS_ENGINE_ADDRESS"
cast send $MOCK "setPrice(int256)" 94000000 --account lorica-testnet --rpc-url arbitrum_sepolia   # $0.94
cast send $CE "reportDepeg(address)" $USDC --account lorica-testnet --rpc-url arbitrum_sepolia
```

`confirmDepeg(1)` only succeeds 24h later, and `submitClaim` requires a 90-day-old position, so the full
payout cannot be shown live on a fresh testnet deployment. It is covered by the mock-based tests
(`test_depegScenario_claimFromReserveAndBackstop`) and should be proven against real Aave with a fork test.
Set the price back with `setPrice(int256) 100000000`.

## 8. Let reviewers try it

```powershell
$REG = "0x...REGISTRY_ADDRESS"
cast send $REG "addFounder(address)" 0xREVIEWER --account lorica-testnet --rpc-url arbitrum_sepolia
```

Founders are capped at 10 (`MAX_FOUNDERS`), and the deployer already uses one slot.

## Known gaps (be upfront about these)

- No external audit yet.
- `AccountingInvariant.t.sol` is a placeholder (its handler only calls `noop`).
- The depeg payout path is tested against mock Aave, not yet against real Aave (fork test pending).
- `script/Deploy.s.sol` decides "mainnet vs testnet" with `block.chainid == 8453`. Running it unchanged
  on Arbitrum One would deploy the **mock** price feed and sequencer stub. Fix that before any non-Base
  mainnet deployment.
