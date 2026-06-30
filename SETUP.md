# Lorica Protocol — Developer Setup

## 1. Install Foundry

Run in PowerShell:

```powershell
(Invoke-WebRequest -Uri https://foundry.paradigm.xyz -UseBasicParsing).Content | pwsh -Command -
```

Then close and reopen your terminal. Verify:

```powershell
forge --version
cast --version
anvil --version
```

## 2. Install Dependencies

From inside `lorica-protocol/`:

```bash
forge install OpenZeppelin/openzeppelin-contracts --no-commit
forge install aave/aave-v3-core --no-commit
forge install smartcontractkit/chainlink --no-commit
forge install foundry-rs/forge-std --no-commit
```

## 3. Configure Environment

```bash
cp .env.example .env
# Fill in all TODO_ values in .env
```

Required values (get from the addresses doc):
- `MULTISIG_ADDRESS` — your Gnosis Safe address
- `USDC_ADDRESS`, `USDT_ADDRESS`
- `AAVE_POOL_ADDRESS` — resolved from PoolAddressesProvider
- `AUSDC_ADDRESS`, `AUSDT_ADDRESS`
- `CHAINLINK_USDC_USD_FEED`, `CHAINLINK_USDT_USD_FEED`
- `BASE_RPC_URL`, `BASE_SEPOLIA_RPC_URL` — from Alchemy
- `DEPLOYER_PRIVATE_KEY` — your deployer wallet private key

## 4. Run Unit Tests

```bash
forge test --match-path "test/unit/*" -v
```

## 5. Run All Tests

```bash
forge test -v
```

## 6. Run Integration Tests with Fork

```bash
forge test --match-path "test/integration/*" --fork-url $BASE_RPC_URL -v
```

## 7. Deploy to Base Sepolia (Testnet)

```bash
source .env
forge script script/Deploy.s.sol --rpc-url base_sepolia --broadcast --verify
```

## 8. Verify Authorization

```bash
forge script script/VerifyAuthorization.s.sol --rpc-url base_sepolia
```

## 9. Deploy to Base Mainnet

Only after testnet is validated:

```bash
forge script script/Deploy.s.sol --rpc-url base --broadcast --verify
```

---

## Address Status

All addresses confirmed. Only remaining items before deployment:

- [ ] `DEPLOYER_PRIVATE_KEY` — your deployer wallet private key
- [ ] `BASE_RPC_URL` / `BASE_SEPOLIA_RPC_URL` — Alchemy key (account not yet set up)
- [ ] `BASESCAN_API_KEY` — for contract verification on Basescan

Everything else is filled in `.env.example`:
- [x] `USDC_ADDRESS` — `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`
- [x] `AAVE_POOL_ADDRESS` — `0xa238dd80c259a72e81d7e4664a9801593f98d1c5`
- [x] `AUSDC_ADDRESS` — `0x4e65fE4DbA92790696d040ac24Aa414708F5c0AB`
- [x] `CHAINLINK_USDC_USD_FEED` — `0x7e860098F58bBFC8648a4311b374B1D669a2bc6B`
- [x] `CHAINLINK_SEQUENCER_FEED` — `0xBCF85224fc0756B9Fa45aA7892530B47e10b6433`
- [x] `MULTISIG_ADDRESS` — `0xDF734c60327ec267B1B5bE1989aBAA687d77bF3B`

Note: USDT excluded — not supported as an Aave V3 Base reserve.
