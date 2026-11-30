# Deploy report: Base mainnet dust proof (Phase 3)

Date: 2026-11-08. Chain: Base (8453).

**Status: both contracts deployed, verified on Sourcify and Basescan, and the router proof succeeded.** On 2026-11-29 the hook got its first live pool and its first mainnet swaps: see [Live hook pool and hook proofs](#live-hook-pool-and-hook-proofs-2026-11-29).

## Addresses

| Item | Address |
|---|---|
| SwapAndSprayRouter | `0x8cfb5eBa99170d284120B885A47b08E28FD27379` |
| SwapAndSprayHook | `0xD5a632a1F24231847f3C0Be6ADEcf209c1830044` |
| Deployer and payer | `0xe0DAa969c50ed9353bCDB9Fd6A3B3EA510F567E3` |
| SprayContract v2 | `0x4B1d57EBFaBDF3F21F30f210a1d95f649E9edD4c` |
| Uniswap v4 PoolManager | `0x498581fF718922c3f8e6A244956aF099B2652b2b` |
| USDC | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |

Hook CREATE2 salt: `0x8df`, through the deployer `0x4e59b44847b379578588920cA78FbF26c0B4956C`. The address's low 14 bits are `0x44`, which is `afterSwap` and `afterSwapReturnDelta` only.

Both contracts return the PoolManager and SprayContract above from `poolManager()` and `spray()`.

## Transactions

| Step | Tx | Block | Gas used |
|---|---|---|---|
| Deploy router | [`0x7d569f58…d0b474`](https://basescan.org/tx/0x7d569f5891e20c97d69c3d7f113a9abe34bd895f399bf1a9da13277234d0b474) | 54,931,165 | 2,110,175 |
| Deploy hook | [`0x5014b1d6…f43cec`](https://basescan.org/tx/0x5014b1d68ed341651f6cfe3785475a05812dda0d25af4d87a7bc9d7ec1f43cec) | 54,931,287 | 1,902,046 |
| Router proof | [`0x2d8a7aca…13bd3ef`](https://basescan.org/tx/0x2d8a7acacf554cc353c14ad9cca8a86e8fbf4ef0416b2cb5ab6f6cc0313bd3ef) | 54,931,464 | 259,061 |

## Actual spend

Measured from the deployer's balance: 1,858,896,947,229,600 wei before, 1,673,826,016,961,080 wei after. USD uses the Chainlink ETH/USD reading taken at preflight, $2,128.0184.

| Item | Wei | USD |
|---|---|---|
| Router deploy, including L1 fee | 44,756,862,658,907 | $0.0952 |
| Hook deploy, including L1 fee | 41,068,812,922,593 | $0.0874 |
| Proof swap gas, including L1 fee | 5,245,254,687,020 | $0.0112 |
| ETH swapped | 94,000,000,000,000 | $0.2000 |
| **Total** | **185,070,930,268,520** | **$0.3938** |

The cap was $1.00. The swapped value was paid out to keyless addresses and to Spray's fee, so it is not recoverable.

## Router proof

Exact-input ETH to USDC, SHARES mode 5000 / 3000 / 2000, on the hookless ETH/USDC 0.30% pool (fee 3000, tick spacing 60). Empty `hookData`. Of the six fee tiers checked at preflight, this pool had the most active liquidity: 500,280,051,151,806,703, against 38,353,885,246,912,251 for the 0.05% pool.

Values below are raw USDC units (6 decimals), read from the transaction's USDC `Transfer` logs. Recipient balances before and after were read at blocks 54,931,463 and 54,931,464.

| Party | Address | Received |
|---|---|---|
| Recipient 1 | `0x478e50965525Ebf9E8e820F7222197a00395298a` | 99,621 |
| Recipient 2 | `0x2cF9A2b297FB4aFa5E48ca0645748927e11fBf12` | 59,772 |
| Recipient 3 | `0xab4348Ca57fdA0441e4CCFB723dbC9c0dC23F2CC` | 39,849 |
| Spray fee recipient | `0x033d3ce3BFd69B1d180869308822075219e771b5` | 597 |
| Payer leftover | deployer | 0 |
| **Pool output** | | **199,839** |

- Recipients were all at zero before the swap and each balance increased by exactly the amount shown.
- Recipients are `keccak256("swapandspray.phase3.recipient.", index)` truncated to 20 bytes. Nobody holds their keys.
- Delivered 199,242. Fee is `floor(199,242 * 30 / 10,000) = 597`, which is Spray's 30 bps with its rounding (29.96 bps effective on this size).
- Delivered + fee = 199,839, the entire output.
- After the transaction the router holds 0 USDC and 0 ETH, and its USDC allowance to Spray is 0.

## Verification

| Contract | Sourcify | Basescan |
|---|---|---|
| Router | `match` on creation and runtime | Source published, solc 0.8.26 |
| Hook | `match` on runtime; creation match is null | Source published, solc 0.8.26 |

The first Basescan submissions stayed "Pending in queue" for more than 10 minutes. A later retry published the source for both contracts.

## Deviations and findings

1. **Proof swap gas limit.** A rehearsal on a local Base fork reverted with Spray's "Insufficient gas" at forge's default limit (357,871), although the swap used about 259,000. Spray needs 150,000 gas remaining before each transfer, as `GAS.md` documents. The mainnet proof used `--gas-estimate-multiplier 300` (limit 825,756). No mainnet transaction failed.
2. **Hook not exercised on mainnet in this phase.** No pool attached it on 2026-11-08, so only its deployment, wiring and address flags were proven then. Superseded on 2026-11-29: see the section below.
3. **Sourcify hook creation match is null.** The runtime bytecode matches. The hook was created through the CREATE2 deployer.
4. **Added `script/RouterProof.s.sol`** for the proof. It was not in Phase 1. It sets the minimum output 3% below the Chainlink feed.
5. **Key handling.** The deploy scripts read `DEPLOYER_PRIVATE_KEY`, which was set per process from `SWAPSPRAY_DUST_KEY`.
6. **Rehearsal.** Both deploys and the proof ran on a local Anvil fork first. Those artifacts were kept out of `broadcast/`, so the `broadcast/*/8453` runs are the mainnet transactions.

Nothing else deviated from Phase 0: the PoolManager, SprayContract address, `feeBps` of 30 and the unpaused state were all confirmed on-chain immediately before use.

## Follow-ups

- **Seed a hook pool and run a live hook proof.** Deliberately not done in this phase. Done on 2026-11-29: see below.

## Live hook pool and hook proofs (2026-11-29)

The first Uniswap v4 pool on SwapAndSprayHook, and the hook's first mainnet swaps: one swap whose output was paid to three recipients in one transaction, and one swap with empty `hookData` that passed through unchanged. Every figure below was read back from mainnet receipts and state.

Signer for this section: `0x867c6c5487Ea8504010B776a7a1475751F1b40a1` (not the 2026-11-08 deployer). Scripts: `script/CreateHookPool.s.sol` and `script/HookProof.s.sol`. Fork tests: `test/fork/HookPool.fork.t.sol`.

### Pool

| Item | Value |
|---|---|
| PoolId | `0xbd23c42a5c49022056edef2dab8f9ce008aeefec1d6ede0c9dbaf82974d4d095` |
| currency0 | `0x0000000000000000000000000000000000000000` (native ETH) |
| currency1 | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` (USDC) |
| fee | 3000 (0.30%, static) |
| tickSpacing | 60 |
| hooks | `0xD5a632a1F24231847f3C0Be6ADEcf209c1830044` |
| Starting sqrtPriceX96 | `3242892520398831218723415` (tick −202,083), copied from the hookless ETH/USDC 3000/60 pool in the same run; Chainlink ETH/USD read $1,675.2791, 0.004% apart |
| Liquidity | 122,156,627,171, full range (ticks −887,220 to 887,220) |
| Position | PositionManager `0x7C5f5A4bBd8fD63184577525326123B519429bDc` tokenId **3262413**, owned by the signer |
| Deposited | 0.002984448312369013 ETH and 5.000000 USDC (about $10 in total), a small test position |

Approvals were exact (5,099,998 raw USDC, the amount plus 2%) and both leftovers (99,998 raw each) were set to 0 afterwards. Both read 0 on-chain: USDC allowance to Permit2, and Permit2 allowance to PositionManager.

### Pool creation transactions

| Step | Tx | Block | Gas limit | Gas used | Fee (L2 + L1), wei |
|---|---|---|---|---|---|
| USDC approve to Permit2 | [`0xfe237c08…bf50082c`](https://basescan.org/tx/0xfe237c0858ae6697a532d159b01cc5d29eda89de8e14435bceb88933bf50082c) | 64,106,353 | 80,988 | 55,377 | 5,815,040,599,129 |
| Permit2 approve to PositionManager | [`0xa69446a9…a6632218`](https://basescan.org/tx/0xa69446a9224f90830d81d4a8fa1001064a39122d68894d71bc54fd74a6632218) | 64,106,364 | 44,591 | 30,490 | 3,201,907,796,901 |
| `initializePool` + mint (multicall) | [`0x2b1749df…846e67d0`](https://basescan.org/tx/0x2b1749dfba421cdba29b5a79e80e2162c7a93895ee8ba937d4c51fc3846e67d0) | 64,106,376 | 575,313 | 416,517 | 43,735,587,138,158 |
| Zero USDC allowance to Permit2 | [`0xad295426…a2c0cbc7`](https://basescan.org/tx/0xad295426fd37200dfef3d1fe1c806877f03854866f2885feb840a432a2c0cbc7) | 64,106,723 | 48,907 | 33,441 | 180,170,597,464 |
| Zero Permit2 allowance to PositionManager | [`0x8c138a56…bb650efe`](https://basescan.org/tx/0x8c138a5692febc6b20956717f3399aa256b678a63605778730e2f6bfbb650efe) | 64,106,734 | 41,983 | 30,396 | 163,809,218,039 |

These five use forge's default gas limit. None of them reaches SprayContract.

### Hook proofs

Both sent through Uniswap's Universal Router `0x6fF5693b99212Da76ad316178A184AB56D299b43` from the signer, with commands `0x10` (V4_SWAP), exact-input ETH to USDC, 29,938,570,616,929 wei (about $0.05) each.

| Proof | Tx | Block | eth_estimateGas | Gas limit | Gas used | Fee (L2 + L1), wei |
|---|---|---|---|---|---|---|
| Payout swap | [`0xe2e2928f…a6e93fd5`](https://basescan.org/tx/0xe2e2928f93339ef125d8e3822782f9da067f223a268dd66161e42916a6e93fd5) | 64,111,905 | 450,969 | 543,462 | 279,607 | 1,679,232,082,350 |
| Pass-through swap | [`0xd706ec25…0db8a531`](https://basescan.org/tx/0xd706ec25a084bcab30f0b727acce97c2b93dcd01337f37bab6dd847f0db8a531) | 64,111,968 | 115,327 | 140,692 | 113,261 | 680,633,201,922 |

Gas limit = `eth_estimateGas` × 1.2, plus 2,300 that forge adds as the stipend on a call that sends ETH. The payout swap used 279,607 gas but needed a limit near 451,000, because SprayContract requires 150,000 gas to remain before each transfer (`SprayContract.sol:271` and `:281`).

**Payout swap.** Actions `0x06` (SWAP_EXACT_IN_SINGLE, `amountOutMinimum` 0, `hookData = abi.encode(PayoutSpec)`) and `0x0c` (SETTLE_ALL ETH). PayoutSpec: SHARES, payer = signer, `minOutput` 47,499 (Chainlink value less 5%), `maxFeeBps` 30, shares 5000 / 3000 / 2000. Raw USDC units:

| Party | Address | Received |
|---|---|---|
| Recipient 0 | `0x6e754113980FC188d1e56Ab4d7862ef36A7016da` | 24,681 |
| Recipient 1 | `0x69E5E79f0Ab0b58A627f5A7f9cB340412D708258` | 14,808 |
| Recipient 2 | `0x54cFbCA3b8f24D509309988898248FA749D9F885` | 9,874 |
| Spray fee recipient | `0x033d3ce3BFd69B1d180869308822075219e771b5` | 148 (139,438 → 139,586) |
| Payer remainder | signer | 0 |
| **Pool output** | | **49,511** |

- Recipients are `keccak256(abi.encodePacked("swapandspray.hookpool.proof.recipient.", index))` truncated to 20 bytes. Nobody holds their keys. All three held 0 USDC the block before.
- Delivered 49,363. Fee is `floor(49,363 * 30 / 10,000) = 148`. Delivered + fee = 49,511, the entire output.
- `SwapSettled` from the hook: payer = signer, poolId = the PoolId above, currencyOut = USDC, output 49,511, total 49,363, fee 148, recipientCount 3, failedCount 0, refund 0.
- Hook and Universal Router held 0 USDC and 0 ETH before and after.

**Pass-through swap.** Same size, empty `hookData`. Actions `0x06` (`amountOutMinimum` 44,999, Chainlink value less 10%), `0x0c` and `0x0f` (TAKE_ALL USDC to the signer). The signer received **48,541** raw USDC (1,191,162 → 1,239,703). The receipt holds two logs, the PoolManager `Swap` and the USDC `Transfer` to the signer. No `SwapSettled` was emitted, so the hook left the swap unchanged.

### Spend

From the signer's balances: 5,439,663,785,800,935 wei and 6,191,162 raw USDC before the first transaction, 2,339,881,951,564,101 wei and 1,239,703 raw USDC after the last. The difference is exactly the liquidity, gas and swapped ETH below. USD uses the Chainlink readings at each preflight: $1,675.2791 (pool creation) and $1,670.0864 (proofs).

| Item | Wei | USD |
|---|---|---|
| Pool creation gas (5 transactions, including L1 fee) | 53,096,515,349,691 | $0.0890 |
| Proof gas (2 transactions, including L1 fee) | 2,359,865,284,272 | $0.0039 |
| ETH swapped in the payout swap (paid out to keyless addresses and Spray's fee) | 29,938,570,616,929 | $0.0500 |
| Pass-through swap: ETH in less USDC back (48,541 raw) | 29,938,570,616,929 in | $0.0015 |
| **Total spend** | | **$0.1444** |

The cap outside the liquidity was $1.00. The liquidity itself (0.002984448312369013 ETH and 5.000000 USDC) remains in position 3262413, owned by the signer.

### Notes

1. **Gas price.** The three pool-creation transactions paid 0.105 gwei, about ten times forge's estimate of 0.011 gwei. The two proofs were sent with the max fee capped at 0.06 gwei and paid 0.006 gwei.
2. **Pool price after the proofs.** On a $10 position each $0.05 swap moves the price about 2%. The payout swap took the pool from $1,675.35 to $1,642.34, and after the pass-through it read $1,610.29, 3.88% below the hookless pool. That is why the pass-through used a 90% minimum and allowed 5% between pool and feed, against 95% and 2.5% for the payout swap. By block 64,113,291 the pool read $1,667.74, so other swaps had already traded on it.
3. **Rehearsal.** Both scripts ran first on a local Anvil fork with the signer unlocked, so no key was used there. Those artifacts were kept out of `broadcast/`.
4. **Build.** `remappings.txt` gained `permit2/=lib/v4-periphery/lib/permit2/`, and the nested submodule `lib/v4-periphery/lib/permit2` (pinned `cc56ad0f`) must be checked out.
