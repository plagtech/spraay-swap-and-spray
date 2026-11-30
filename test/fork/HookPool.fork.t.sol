// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {IV4Router} from "v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {SwapAndSprayHook} from "../../src/SwapAndSprayHook.sol";
import {CreateHookPoolScript} from "../../script/CreateHookPool.s.sol";
import {HookProofScript, IUniversalRouter} from "../../script/HookProof.s.sol";

interface IERC721Owner {
    function ownerOf(uint256 tokenId) external view returns (address);
}

interface ISprayFeeRecipient {
    function feeRecipient() external view returns (address);
}

/// @dev Exposes the execute step with a plan built earlier, to simulate a front-run
contract CreateHookPoolHarness is CreateHookPoolScript {
    function executeAs(Plan memory plan, address signer) external returns (Result memory r) {
        vm.startBroadcast(signer);
        r = _execute(plan, signer);
        vm.stopBroadcast();
    }
}

/// @dev The pool exists only in this fork's local state, which vm.rpc's eth_estimateGas cannot see. This
/// stands in for it the way eth_estimateGas works: bisect for the smallest call gas that succeeds, then add
/// the transaction's intrinsic gas. The real vm.rpc path runs in the Anvil rehearsal.
contract HookProofHarness is HookProofScript {
    uint256 public lastGasUsed;

    function _estimateGas(address from, uint256 value, bytes memory data) internal override returns (uint256) {
        uint256 lo = 21_000;
        uint256 hi = 3_000_000;
        while (hi - lo > 50) {
            uint256 mid = (lo + hi) / 2;
            uint256 snap = vm.snapshotState();
            vm.prank(from, from);
            (bool ok,) = UNIVERSAL_ROUTER.call{value: value, gas: mid}(data);
            vm.revertToState(snap);
            if (ok) hi = mid;
            else lo = mid;
        }
        // revertToState does not drop logs recorded by the trial calls; drain them so callers see only the real one
        vm.getRecordedLogs();
        uint256 intrinsic = 21_000;
        for (uint256 i; i < data.length; ++i) {
            intrinsic += data[i] == 0 ? 4 : 16;
        }
        return hi + intrinsic;
    }
}

/// @notice Runs CreateHookPoolScript and HookProofScript against a Base fork pinned before the real pool
/// creation. Skipped unless BASE_RPC_URL is set.
contract HookPoolForkTest is Test {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    IPoolManager constant POOL_MANAGER = IPoolManager(0x498581fF718922c3f8e6A244956aF099B2652b2b);
    address constant POSM = 0x7C5f5A4bBd8fD63184577525326123B519429bDc;
    IAllowanceTransfer constant PERMIT2 = IAllowanceTransfer(0x000000000022D473030F116dDEE9F6B43aC78BA3);
    address constant UR = 0x6fF5693b99212Da76ad316178A184AB56D299b43;
    address constant HOOK = 0xD5a632a1F24231847f3C0Be6ADEcf209c1830044;
    address constant SPRAY = 0x4B1d57EBFaBDF3F21F30f210a1d95f649E9edD4c;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant SIGNER = 0x867c6c5487Ea8504010B776a7a1475751F1b40a1;
    /// @dev Phase 0 recon block, Nov 29 2026. The pool does not exist here.
    uint256 constant FORK_BLOCK = 64_098_568;

    bytes32 constant SWAP_SETTLED =
        keccak256("SwapSettled(address,bytes32,address,uint256,uint256,uint256,uint256,uint256,uint256)");

    CreateHookPoolScript pool;
    HookProofHarness proof;
    CreateHookPoolScript.Result result;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, FORK_BLOCK);
        assertEq(block.chainid, 8453);

        // Fund the signer with deal so the test doesn't depend on its live balances
        vm.deal(SIGNER, 0.01 ether);
        deal(USDC, SIGNER, 10e6);

        pool = new CreateHookPoolScript();
        proof = new HookProofHarness();
    }

    // ---------------------------------------------------------------- pool creation

    function _create() internal {
        PoolId id = pool.poolKey().toId();
        uint256 posmEthBefore = POSM.balance;
        uint256 posmUsdcBefore = IERC20(USDC).balanceOf(POSM);
        uint256 signerEthBefore = SIGNER.balance;
        uint256 signerUsdcBefore = IERC20(USDC).balanceOf(SIGNER);

        result = pool.runAs(SIGNER);

        assertEq(PoolId.unwrap(result.id), PoolId.unwrap(id));
        assertEq(POSM.balance, posmEthBefore, "ETH left in posm");
        assertEq(IERC20(USDC).balanceOf(POSM), posmUsdcBefore, "USDC left in posm");
        assertEq(signerEthBefore - SIGNER.balance, result.ethUsed, "signer ETH spend != used");
        assertEq(signerUsdcBefore - IERC20(USDC).balanceOf(SIGNER), result.usdcUsed, "signer USDC spend != used");
    }

    function test_Fork_CreateHookPool_InitializesAndMints() public {
        _create();

        assertEq(IERC721Owner(POSM).ownerOf(result.tokenId), SIGNER, "position owner");
        assertEq(POOL_MANAGER.getLiquidity(result.id), result.liquidity, "liquidity");
        (uint160 sqrtPriceX96,,,) = POOL_MANAGER.getSlot0(result.id);
        assertEq(sqrtPriceX96, result.sqrtPriceX96, "price");
        assertGt(result.ethUsed, 0);
        assertGt(result.usdcUsed, 0);
        assertLe(result.ethUsed, result.amount0Max);
        assertLe(result.usdcUsed, result.amount1Max);

        // Leftover approvals are at most the unused slack, then zeroAllowances clears both
        uint256 slack = result.amount1Max - result.usdcUsed;
        (uint160 p2Amount,,) = PERMIT2.allowance(SIGNER, USDC, POSM);
        assertLe(p2Amount, slack, "permit2 allowance > slack");
        assertLe(IERC20(USDC).allowance(SIGNER, address(PERMIT2)), slack, "erc20 allowance > slack");

        pool.zeroAllowancesAs(SIGNER);
        (p2Amount,,) = PERMIT2.allowance(SIGNER, USDC, POSM);
        assertEq(p2Amount, 0);
        assertEq(IERC20(USDC).allowance(SIGNER, address(PERMIT2)), 0);
    }

    function test_Fork_CreateHookPool_RevertsIfRunTwice() public {
        _create();
        vm.expectRevert(bytes("CreateHookPool: pool already initialized"));
        pool.buildPlan(SIGNER);
    }

    /// Someone initializes our key at another price between the plan and the multicall.
    /// initializePool swallows the failure, so the script must catch it and revert.
    function test_Fork_CreateHookPool_RevertsIfFrontRunNearPrice() public {
        _frontRunThenExpect(10_025, 10_000, bytes("CreateHookPool: initializePool failed (pool already initialized?)"));
    }

    function test_Fork_CreateHookPool_RevertsIfFrontRunSamePrice() public {
        _frontRunThenExpect(1, 1, bytes("CreateHookPool: initializePool failed (pool already initialized?)"));
    }

    /// Far off: the 2% amount caps in MINT_POSITION revert before the script's check.
    function test_Fork_CreateHookPool_RevertsIfFrontRunFarPrice() public {
        _frontRunThenExpect(105, 100, bytes(""));
    }

    function _frontRunThenExpect(uint256 num, uint256 den, bytes memory err) internal {
        CreateHookPoolHarness harness = new CreateHookPoolHarness();
        CreateHookPoolScript.Plan memory plan = harness.buildPlan(SIGNER);
        POOL_MANAGER.initialize(plan.key, uint160(uint256(plan.sqrtPriceX96) * num / den));

        if (err.length == 0) vm.expectRevert();
        else vm.expectRevert(err);
        harness.executeAs(plan, SIGNER);
    }

    // ---------------------------------------------------------------- proofs

    function _payout() internal returns (HookProofScript.Sent memory s, uint256 total, uint256 fee) {
        address feeTo = ISprayFeeRecipient(SPRAY).feeRecipient();
        uint256 feeBefore = IERC20(USDC).balanceOf(feeTo);
        uint256 payerBefore = IERC20(USDC).balanceOf(SIGNER);
        uint256 ethBefore = SIGNER.balance;
        HookProofScript.Quote memory q = proof.payoutQuote();

        vm.recordLogs();
        s = proof.payoutSwapAs(SIGNER);
        _assertSettled(vm.getRecordedLogs(), q.minOutput);

        address[] memory rs = proof.recipients();
        uint256 r0 = IERC20(USDC).balanceOf(rs[0]);
        uint256 r1 = IERC20(USDC).balanceOf(rs[1]);
        uint256 r2 = IERC20(USDC).balanceOf(rs[2]);
        total = r0 + r1 + r2;
        fee = IERC20(USDC).balanceOf(feeTo) - feeBefore;
        assertGt(r2, 0);
        assertEq(r0, total * 5000 / 10_000, "50%");
        assertEq(r1, total * 3000 / 10_000, "30%");
        assertEq(r2, total - r0 - r1, "20% + dust");
        assertEq(fee, total * 30 / 10_000, "Spray 0.3% fee");
        assertLe(IERC20(USDC).balanceOf(SIGNER) - payerBefore, 1, "payer remainder > 1 wei");
        assertEq(ethBefore - SIGNER.balance, q.amountIn, "signer ETH spend != amountIn");
        assertEq(IERC20(USDC).balanceOf(HOOK), 0, "hook USDC");
        assertEq(HOOK.balance, 0, "hook ETH");
        assertEq(IERC20(USDC).balanceOf(UR), 0, "router USDC");
        assertEq(UR.balance, 0, "router ETH");
    }

    function _assertSettled(Vm.Log[] memory logs, uint256 minOutput) internal view {
        uint256 seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != HOOK || logs[i].topics[0] != SWAP_SETTLED) continue;
            ++seen;
            assertEq(address(uint160(uint256(logs[i].topics[1]))), SIGNER, "payer");
            assertEq(logs[i].topics[2], PoolId.unwrap(pool.poolKey().toId()), "poolId");
            assertEq(address(uint160(uint256(logs[i].topics[3]))), USDC, "currencyOut");
            (uint256 output,,, uint256 count, uint256 failed,) =
                abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, uint256));
            assertGe(output, minOutput, "output < minOutput");
            assertEq(count, 3, "recipientCount");
            assertEq(failed, 0, "failedCount");
        }
        assertEq(seen, 1, "SwapSettled count");
    }

    function _assertNoSettled(Vm.Log[] memory logs) internal pure {
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics.length == 0 || logs[i].topics[0] != SWAP_SETTLED, "unexpected SwapSettled");
        }
    }

    function test_Fork_HookProof_PayoutSwap() public {
        _create();
        (HookProofScript.Sent memory s, uint256 total, uint256 fee) = _payout();
        assertEq(s.gasLimit, s.gasEstimate * 120 / 100);
        emit log_named_uint("payout eth_estimateGas stand-in", s.gasEstimate);
        emit log_named_uint("payout gas limit", s.gasLimit);
        emit log_named_uint("payout total to recipients", total);
        emit log_named_uint("payout Spray fee", fee);
    }

    /// Run in the Phase 3 order: payout first, so the pass-through sees the pool after the payout moved it
    function test_Fork_HookProof_PassThroughAfterPayout() public {
        _create();
        _payout();
        _passThrough();
    }

    function test_Fork_HookProof_PassThroughAlone() public {
        _create();
        _passThrough();
    }

    function _passThrough() internal {
        uint256 before = IERC20(USDC).balanceOf(SIGNER);
        HookProofScript.Quote memory q = proof.passThroughQuote();
        vm.recordLogs();
        HookProofScript.Sent memory s = proof.passThroughSwapAs(SIGNER, vm.getNonce(SIGNER));
        _assertNoSettled(vm.getRecordedLogs());
        uint256 received = IERC20(USDC).balanceOf(SIGNER) - before;
        assertGe(received, q.minOutput, "received < minOutput");
        assertEq(IERC20(USDC).balanceOf(HOOK), 0, "hook USDC");
        emit log_named_uint("pass-through eth_estimateGas stand-in", s.gasEstimate);
        emit log_named_uint("pass-through gas limit", s.gasLimit);
        emit log_named_uint("pass-through USDC to signer", received);
        emit log_named_uint("pass-through minOutput", q.minOutput);
    }

    function test_Fork_HookProof_PayoutRevertsIfRunTwice() public {
        _create();
        _payout();
        vm.expectRevert(bytes("HookProof: recipient already funded"));
        proof.payoutSwapAs(SIGNER);
    }

    function test_Fork_HookProof_PassThroughRevertsIfRunTwice() public {
        _create();
        uint64 nonce = vm.getNonce(SIGNER);
        proof.passThroughSwapAs(SIGNER, nonce);
        vm.expectRevert(bytes("HookProof: unexpected nonce (already sent?)"));
        proof.passThroughSwapAs(SIGNER, nonce);
    }

    /// Same input; payout minimum is 95% of the Chainlink value, pass-through 90%
    function test_Fork_HookProof_QuoteMinimums() public {
        _create();
        HookProofScript.Quote memory p = proof.payoutQuote();
        HookProofScript.Quote memory t = proof.passThroughQuote();
        assertEq(p.amountIn, t.amountIn);
        uint256 feedValue = uint256(p.amountIn) * p.feedUsd8 / 1e20;
        assertEq(p.minOutput, feedValue * 95 / 100, "payout 95%");
        assertEq(t.minOutput, feedValue * 90 / 100, "pass-through 90%");
    }

    /// After both swaps the pool sits between 2.5% and 5% below the feed: the payout check (2.5%) refuses,
    /// the pass-through check (5%) still accepts
    function test_Fork_HookProof_QuoteDeviationLimits() public {
        _create();
        _payout();
        _passThrough();
        HookProofScript.Quote memory t = proof.passThroughQuote();
        uint256 gapBps = (t.feedUsd8 - t.poolUsd8) * 10_000 / t.feedUsd8;
        emit log_named_uint("pool below feed after both swaps, bps", gapBps);
        assertGt(gapBps, 250);
        assertLe(gapBps, 500);
        vm.expectRevert(bytes("HookProof: pool price too far from feed"));
        proof.payoutQuote();
    }

    function test_Fork_HookProof_RevertsBeforePoolExists() public {
        vm.expectRevert(bytes("HookProof: pool not initialized"));
        proof.payoutQuote();
        vm.expectRevert(bytes("HookProof: pool not initialized"));
        proof.passThroughQuote();
    }

    /// Exact-output with hookData through the Universal Router reverts in the hook
    function test_Fork_HookProof_ExactOutputWithHookDataReverts() public {
        _create();
        HookProofScript.Quote memory q = proof.payoutQuote();
        bytes memory actions = abi.encodePacked(uint8(Actions.SWAP_EXACT_OUT_SINGLE), uint8(Actions.SETTLE_ALL));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            IV4Router.ExactOutputSingleParams(
                proof.poolKey(), true, uint128(q.minOutput), q.amountIn * 2, abi.encode(proof.payoutSpec(SIGNER, q))
            )
        );
        params[1] = abi.encode(Currency.wrap(address(0)), uint256(q.amountIn) * 2);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);

        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                HOOK,
                IHooks.afterSwap.selector,
                abi.encodeWithSelector(SwapAndSprayHook.ExactOutputNotSupported.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        vm.prank(SIGNER, SIGNER);
        IUniversalRouter(UR).execute{value: uint256(q.amountIn) * 2}(abi.encodePacked(uint8(0x10)), inputs, q.deadline);
    }
}
