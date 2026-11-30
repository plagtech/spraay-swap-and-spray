# SwapAndSpray

*A hook that makes a swap pay a list of people instead of one wallet.*

SwapAndSpray delivers a Uniswap v4 swap's output to up to 200 recipients in one transaction through Spraay's batch contract on Base. There is no intermediate balance in the payer's wallet and no second transaction.

## How this differs from BatchDistributeHook

| | BatchDistributeHook (v2, 0x2aB8…1010) | SwapAndSprayHook (0xD5a6…0044) |
|---|---|---|
| Who calls it | Pool operator / launchpad | The swapper |
| When | After the fact — a standalone call | Inside the swap, in afterSwap |
| What it does | Pushes tokens the caller already holds to up to 200 recipients | Takes the swap's output and pays up to 200 recipients before it reaches the swapper |
| Callbacks | afterInitialize (registers the pool) + afterDonate (emits an event); no return delta | afterSwap + afterSwapReturnDelta |
| Needs a pool with the hook | Yes, the pool must be initialized with it, but swaps on that pool are unaffected | Yes (or use SwapAndSprayRouter on any pool) |

Both settle through the same SprayContract; they solve different problems and are listed separately in the Uniswap hooklist: [BatchDistributeHook](https://github.com/Uniswap/hooklist/blob/main/hooks/base/0x2ab86a34661c0629c62a0f1980c96d41ea471010.json) ([source](https://github.com/plagtech/spraay-uniswap-v4-hook)) and [SwapAndSprayHook](https://github.com/Uniswap/hooklist/blob/main/hooks/base/0xd5a632a1f24231847f3c0be6adecf209c1830044.json).

## Deployments

Base mainnet (chain ID 8453). SwapAndSprayHook is [listed in the official Uniswap hooklist](https://github.com/Uniswap/hooklist/blob/main/hooks/base/0xd5a632a1f24231847f3c0be6adecf209c1830044.json).

| Contract | Address | Source |
|---|---|---|
| SwapAndSprayRouter | `0x8cfb5eBa99170d284120B885A47b08E28FD27379` | [Sourcify](https://repo.sourcify.dev/8453/0x8cfb5eBa99170d284120B885A47b08E28FD27379) |
| SwapAndSprayHook | `0xD5a632a1F24231847f3C0Be6ADEcf209c1830044` | [Sourcify](https://repo.sourcify.dev/8453/0xD5a632a1F24231847f3C0Be6ADEcf209c1830044) |
| SprayContract v2 | `0x4B1d57EBFaBDF3F21F30f210a1d95f649E9edD4c` | Existing Spraay contract |
| Uniswap v4 PoolManager | `0x498581fF718922c3f8e6A244956aF099B2652b2b` | Existing Uniswap contract |

The hook is live on an ETH/USDC pool on Base, with a mainnet payout swap and a pass-through swap. See [Live pool on Base](#live-pool-on-base).

### Router proof

[`0x2d8a7acacf554cc353c14ad9cca8a86e8fbf4ef0416b2cb5ab6f6cc0313bd3ef`](https://basescan.org/tx/0x2d8a7acacf554cc353c14ad9cca8a86e8fbf4ef0416b2cb5ab6f6cc0313bd3ef) swapped 0.000094 ETH (about $0.20) on the hookless ETH/USDC 0.30% pool and paid the output in SHARES mode, 50/30/20, to three keyless addresses. Amounts are raw USDC units (6 decimals).

| Party | Address | USDC received |
|---|---|---|
| Recipient 1 | `0x478e50965525Ebf9E8e820F7222197a00395298a` | 99,621 |
| Recipient 2 | `0x2cF9A2b297FB4aFa5E48ca0645748927e11fBf12` | 59,772 |
| Recipient 3 | `0xab4348Ca57fdA0441e4CCFB723dbC9c0dC23F2CC` | 39,849 |
| Spray fee recipient (30 bps of 199,242, rounded down) | `0x033d3ce3BFd69B1d180869308822075219e771b5` | 597 |
| **Pool output** | | **199,839** |

Full details are in [DEPLOY-REPORT.md](DEPLOY-REPORT.md).

## Live pool on Base

A native ETH / USDC pool attaches SwapAndSprayHook. Its liquidity is **a small test position** (about $5 of ETH and $5 of USDC, full range, PositionManager tokenId 3262413), so expect large price impact. Treat it as a demonstration pool, not a trading venue.

| Pool key | Value |
|---|---|
| PoolId | `0xbd23c42a5c49022056edef2dab8f9ce008aeefec1d6ede0c9dbaf82974d4d095` |
| currency0 | `0x0000000000000000000000000000000000000000` (native ETH) |
| currency1 | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` (USDC) |
| fee | 3000 |
| tickSpacing | 60 |
| hooks | `0xD5a632a1F24231847f3C0Be6ADEcf209c1830044` |

| Transaction | Basescan |
|---|---|
| Pool creation (`initializePool` + mint) | [`0x2b1749df…846e67d0`](https://basescan.org/tx/0x2b1749dfba421cdba29b5a79e80e2162c7a93895ee8ba937d4c51fc3846e67d0) |
| Payout swap: $0.05 of ETH in, 49,511 raw USDC out, paid 50/30/20 to three addresses in one transaction, `SwapSettled` with `failedCount` 0 | [`0xe2e2928f…a6e93fd5`](https://basescan.org/tx/0xe2e2928f93339ef125d8e3822782f9da067f223a268dd66161e42916a6e93fd5) |
| Pass-through swap: same size, empty `hookData`, 48,541 raw USDC to the swapper, no `SwapSettled` | [`0xd706ec25…0db8a531`](https://basescan.org/tx/0xd706ec25a084bcab30f0b727acce97c2b93dcd01337f37bab6dd847f0db8a531) |

### Building `hookData`

```solidity
address[] memory recipients = new address[](3);
uint256[] memory shares = new uint256[](3);
(recipients[0], recipients[1], recipients[2]) = (alice, bob, carol);
(shares[0], shares[1], shares[2]) = (5000, 3000, 2000); // bps, must sum to 10000

bytes memory hookData = abi.encode(
    PayoutSpec({
        mode: 0,               // SHARES
        payer: msg.sender,     // gets any remainder or undelivered amount; must be able to receive it
        minOutput: minOut,     // your real slippage limit, gross output before Spray's fee
        maxFeeBps: 30,         // Spray's current fee
        recipients: recipients,
        values: shares
    })
);
```

Empty `hookData` makes an ordinary swap: the hook returns at once and the swapper receives the output.

### Calling it through the Universal Router

The proofs used Uniswap's Universal Router on Base, `0x6fF5693b99212Da76ad316178A184AB56D299b43`, called from a plain wallet:

```solidity
bytes memory actions = abi.encodePacked(
    uint8(0x06), // SWAP_EXACT_IN_SINGLE
    uint8(0x0c)  // SETTLE_ALL
);
bytes[] memory params = new bytes[](2);
params[0] = abi.encode(IV4Router.ExactInputSingleParams({
    poolKey: key,            // the pool key above
    zeroForOne: true,        // ETH -> USDC
    amountIn: amountIn,
    amountOutMinimum: 0,     // must be 0: the hook takes the output, so the router sees 0
    hookData: hookData
}));
params[1] = abi.encode(Currency.wrap(address(0)), uint256(amountIn)); // pay the ETH in

bytes[] memory inputs = new bytes[](1);
inputs[0] = abi.encode(actions, params);

universalRouter.execute{value: amountIn}( // msg.value must equal amountIn
    abi.encodePacked(uint8(0x10)),         // commands: V4_SWAP
    inputs,
    deadline
);
```

No TAKE action is needed, because the swapper's output delta is 0. A nonzero `amountOutMinimum` reverts with `V4TooLittleReceived`. Send `msg.value` equal to `amountIn`: `SETTLE_ALL` pays the exact debt, and any extra ETH would stay in the router. `script/HookProof.s.sol` builds both proof calls.

Limits (see [Hook limits](#hook-limits)):

- **Exact-input only.** An exact-output swap with `hookData` reverts with `ExactOutputNotSupported`.
- **Single-hop or final-hop only.** The hook takes the whole output, so a later hop would have nothing to swap. This is not enforced.

**Gas limit: use `eth_estimateGas` plus 20%.** SprayContract requires 150,000 gas to remain before each transfer, so a limit based on the gas a swap uses reverts with "Insufficient gas". The payout swap used 279,607 gas, while `eth_estimateGas` returned 450,969; it was sent with a limit of 543,462 (the estimate × 1.2, plus forge's 2,300 stipend for a call that sends ETH).

## Two entry points

| | `SwapAndSprayRouter` | `SwapAndSprayHook` |
|---|---|---|
| Works on | Any v4 pool, with or without a hook | Pools that attach the hook |
| Exact-output | Yes (primary path) | **No** |
| Exact-input | Yes | Yes |
| Payout passed as | Calldata | `hookData` |
| Slippage | `amountLimit` and `spec.minOutput` | `spec.minOutput` only |

The hook is pool-bound. The router is pool-agnostic, so it can use the deepest pool available. The router always passes empty `hookData`, so on a pool that has the hook attached, the router settles and the hook stays out of it.

Both contracts have no owner, no admin functions, no storage and no fee of their own.

### Hook limits

- **Exact-input only.** A v4 `afterSwap` return delta applies to the unspecified currency, which on exact-output is the input. The hook reverts on exact-output when `hookData` is set.
- **Single-hop or final-hop only. This is not enforced, because a hook cannot see the route.** The hook takes the whole output, so a later hop has nothing to swap.
- **A router's own minimum-output check sees 0.** Set it to 0 and put your real minimum in `spec.minOutput`.

Empty `hookData` passes a swap through unchanged.

## Payout spec

```solidity
struct PayoutSpec {
    uint8 mode;           // 0 = SHARES, 1 = AMOUNTS
    address payer;        // receives any remainder and undelivered funds
    uint256 minOutput;    // minimum gross swap output, before the Spray fee
    uint256 maxFeeBps;    // reverts if Spray's live fee is above this
    address[] recipients; // 1 to 200
    uint256[] values;     // bps summing to 10000, or raw token amounts
}
```

**SHARES** splits the output by basis points. The router or hook sprays the largest amount the output can cover after Spray's fee, and flooring dust goes to the last recipient. Spray's rounded fee makes a few outputs impossible to spend exactly, so at most 1 wei can remain, and it goes to `payer`. A share that rounds to zero reverts the swap.

**AMOUNTS** pays fixed amounts. On exact-output, `amountSpecified` must equal `router.requiredOutput(spec)`, so nothing is left over. On exact-input, anything above the amounts and fee goes to `payer`. If the output cannot cover them, the swap reverts rather than paying less.

## Refunds

Spraay skips a recipient whose transfer fails and pushes the undelivered amount and its unused fee back to the caller in the same call. SwapAndSpray measures that by balance change and forwards it to `payer` in the same transaction. There is no ledger and nothing to claim.

**If the payer cannot receive the refund, the whole swap reverts.** This applies to a non-payable contract or a USDC-blocklisted address. If every recipient fails, the swap also reverts.

A successful swap does not mean every recipient was paid. Check `failedCount` in the `SwapSettled` event, or Spray's `RecipientFailed` events.

## Fees

Spraay charges **30 bps on top of the amount delivered**, read live from the contract. Uniswap pool fees apply as normal. SwapAndSpray adds no fee.

Spraay's owner can pause the contract or raise the fee to at most 5%. While it is paused, payouts revert. `maxFeeBps` protects you from a fee above what you agreed to.

Fee-on-transfer, rebasing and callback tokens are not supported by Spraay.

## Gas limits for callers

**Call the router with a gas limit from `eth_estimateGas` plus a buffer of at least 20%.** Spray requires about 150,000 gas to remain before every transfer, so a tight limit reverts late with "Insufficient gas", even when the limit is above the gas the call would use.

The mainnet proof used 259,061 gas under a 3× limit of 825,756. For that same call, a 275,000 limit reverts and `eth_estimateGas` returns 396,878. Measurements are in [GAS.md](GAS.md).

## Base addresses used

| Contract | Address |
|---|---|
| SprayContract v2 | `0x4B1d57EBFaBDF3F21F30f210a1d95f649E9edD4c` |
| Uniswap v4 PoolManager | `0x498581fF718922c3f8e6A244956aF099B2652b2b` |
| USDC | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |

## Develop

```
git submodule update --init --recursive
forge test
forge test --fork-url https://mainnet.base.org --isolate
```

`forge test` skips the fork tests when not forking Base. No API key is needed. `test/fork/HookPool.fork.t.sol` forks a pinned block from `BASE_RPC_URL` and skips itself when that variable is unset. The RPC must serve historical state.

Dependencies are pinned as submodules: v4-core `d153b048`, v4-periphery `7ebd04b1`.

Building requires `git submodule update --init --recursive`: the scripts import Permit2 from the nested submodule `lib/v4-periphery/lib/permit2`.

## Licence

MIT. See [LICENSE](LICENSE).
