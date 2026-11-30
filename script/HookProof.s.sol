// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {IV4Router} from "v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "v4-periphery/src/libraries/Actions.sol";

import {PayoutSpec} from "../src/libraries/PayoutSpec.sol";

interface IUniversalRouter {
    /// @dev UniversalRouter.sol:35 in the verified source at 0x6ff5693b99212da76ad316178a184ab56d299b43
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
}

interface IPriceFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface ISprayView {
    function feeBps() external view returns (uint256);
    function feeRecipient() external view returns (address);
}

/**
 * Phase 3 mainnet proofs on the SwapAndSprayHook ETH/USDC 3000/60 pool, sent through Uniswap's deployed
 * Universal Router as V4_SWAP (0x10) with actions SWAP_EXACT_IN_SINGLE (0x06) then SETTLE_ALL (0x0c).
 *
 * Payout swap: about $0.05 of ETH in, hookData = abi.encode(PayoutSpec) with SHARES 5000/3000/2000 to three
 * keyless recipients, payer = signer, maxFeeBps 30, minOutput = Chainlink value of the input less 5%, pool
 * within 2.5% of the feed.
 * The hook takes the whole output, so the router's own amountOutMinimum must be 0 (V4Router.sol:88-90)
 * and nothing is taken; minOutput in the PayoutSpec is the slippage check. Re-run guard: every recipient
 * must hold 0 USDC.
 *   forge script script/HookProof.s.sol:HookProofScript --sig "payoutSwap()" --rpc-url $BASE_RPC_URL -vvv
 *
 * Pass-through swap: the same size with empty hookData, plus TAKE_ALL (0x0f) of the USDC to the signer, with
 * a minimum of 90% of the Chainlink value and the pool allowed up to 5% from the feed (the payout swap
 * runs first and leaves the thin pool ~2% below the feed). Re-run guard: the signer's nonce must equal the one passed.
 *   forge script script/HookProof.s.sol:HookProofScript --sig "passThroughSwap(uint64)" <nonce> --rpc-url ...
 *
 * Add --broadcast only with LP's go.
 *
 * Gas limit: each swap is sent with an explicit gas limit of eth_estimateGas plus 20%. The estimate is
 * requested from the RPC the script runs against (vm.rpc), for the exact calldata, value and sender that
 * are then broadcast; forge uses an explicit call gas as the transaction gas limit. This is required
 * because SprayContract v2 needs 150,000 gas left before each transfer (SprayContract.sol:271 and :281):
 * a limit derived from gas used, such as forge's default 1.3x, reverts with "Insufficient gas"
 * (tx 0x357b3025...40655c50 on Nov 28). eth_estimateGas searches for the smallest limit that succeeds,
 * so it includes that headroom.
 */
contract HookProofScript is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint256 internal constant BASE_CHAIN_ID = 8453;
    IPoolManager internal constant POOL_MANAGER = IPoolManager(0x498581fF718922c3f8e6A244956aF099B2652b2b);
    address internal constant UNIVERSAL_ROUTER = 0x6fF5693b99212Da76ad316178A184AB56D299b43;
    address internal constant HOOK = 0xD5a632a1F24231847f3C0Be6ADEcf209c1830044;
    address internal constant SPRAY = 0x4B1d57EBFaBDF3F21F30f210a1d95f649E9edD4c;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    IPriceFeed internal constant ETH_USD_FEED = IPriceFeed(0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70);
    address internal constant EXPECTED_SIGNER = 0x867c6c5487Ea8504010B776a7a1475751F1b40a1;

    uint8 internal constant V4_SWAP = 0x10; // Commands.sol:35
    uint256 internal constant SWAP_USD8 = 0.05e8; // $0.05 of ETH per swap
    /// @dev Payout: 5% below Chainlink, for the 0.3% pool fee plus ~1% impact on a $10 pool
    uint256 internal constant PAYOUT_MIN_OUTPUT_PCT = 95;
    /// @dev Pass-through: 10% below Chainlink. It runs after the payout swap has already moved the
    /// unarbitraged pool ~2% below the feed, then pays the fee and its own ~1% impact on top (LP ruling, Nov 29)
    uint256 internal constant PASS_THROUGH_MIN_OUTPUT_PCT = 90;
    uint256 internal constant SPRAY_FEE_BPS = 30;
    uint256 internal constant MAX_FEED_AGE = 1 hours;
    /// @dev Largest pool-vs-feed gap accepted before sending. The pool is not arbitraged, so it drifts from
    /// the feed. Payout: 2.5%. Pass-through: 5%, since the payout swap alone moves the pool ~2% (LP ruling, Nov 29)
    uint256 internal constant PAYOUT_MAX_POOL_DEVIATION_BPS = 250;
    uint256 internal constant PASS_THROUGH_MAX_POOL_DEVIATION_BPS = 500;
    uint256 internal constant GAS_RESERVE = 0.0002 ether;
    uint256 internal constant GAS_BUFFER_PCT = 20;
    uint256 internal constant DEADLINE = 10 minutes;

    string internal constant RECIPIENT_LABEL = "swapandspray.hookpool.proof.recipient.";

    struct Quote {
        uint128 amountIn;
        uint256 feedUsd8;
        uint256 poolUsd8;
        uint256 minOutput;
        uint256 deadline;
    }

    struct Sent {
        uint256 gasEstimate;
        uint256 gasLimit;
    }

    // ---------------------------------------------------------------- entry points

    function payoutSwap() external returns (Sent memory) {
        return _payout(EXPECTED_SIGNER, _key(), true);
    }

    function payoutSwapAs(address signer) external returns (Sent memory) {
        return _payout(signer, 0, false);
    }

    function passThroughSwap(uint64 expectedNonce) external returns (Sent memory) {
        return _passThrough(EXPECTED_SIGNER, _key(), true, expectedNonce);
    }

    function passThroughSwapAs(address signer, uint64 expectedNonce) external returns (Sent memory) {
        return _passThrough(signer, 0, false, expectedNonce);
    }

    // ---------------------------------------------------------------- views

    function recipient(uint256 index) public pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(RECIPIENT_LABEL, index)))));
    }

    function recipients() public pure returns (address[] memory rs) {
        rs = new address[](3);
        for (uint256 i; i < 3; ++i) {
            rs[i] = recipient(i);
        }
    }

    function shares() public pure returns (uint256[] memory vs) {
        vs = new uint256[](3);
        (vs[0], vs[1], vs[2]) = (5000, 3000, 2000);
    }

    function poolKey() public pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(address(0)), Currency.wrap(USDC), 3000, 60, IHooks(HOOK));
    }

    /// @notice Payout swap: minOutput 95% of the Chainlink value, pool within 2.5% of the feed
    function payoutQuote() public view returns (Quote memory) {
        return _quote(PAYOUT_MIN_OUTPUT_PCT, PAYOUT_MAX_POOL_DEVIATION_BPS);
    }

    /// @notice Pass-through swap: minimum 90% of the Chainlink value, pool within 5% of the feed
    function passThroughQuote() public view returns (Quote memory) {
        return _quote(PASS_THROUGH_MIN_OUTPUT_PCT, PASS_THROUGH_MAX_POOL_DEVIATION_BPS);
    }

    /// @notice Checks the pool and feed and sizes the swap. Reverts if any check fails.
    function _quote(uint256 minOutputPct, uint256 maxDeviationBps) internal view returns (Quote memory q) {
        require(block.chainid == BASE_CHAIN_ID, "HookProof: not Base");
        require(ISprayView(SPRAY).feeBps() <= SPRAY_FEE_BPS, "HookProof: Spray fee above 30 bps");

        PoolId id = poolKey().toId();
        (uint160 sqrtPriceX96,,,) = POOL_MANAGER.getSlot0(id);
        require(sqrtPriceX96 != 0, "HookProof: pool not initialized");
        require(POOL_MANAGER.getLiquidity(id) > 0, "HookProof: pool has no liquidity");
        q.poolUsd8 = (uint256(sqrtPriceX96) * uint256(sqrtPriceX96) * 1e20) >> 192;

        (, int256 answer,, uint256 updatedAt,) = ETH_USD_FEED.latestRoundData();
        require(answer > 0, "HookProof: bad feed answer");
        require(block.timestamp - updatedAt <= MAX_FEED_AGE, "HookProof: stale feed");
        q.feedUsd8 = uint256(answer);
        uint256 diff = q.poolUsd8 > q.feedUsd8 ? q.poolUsd8 - q.feedUsd8 : q.feedUsd8 - q.poolUsd8;
        require(diff * 10_000 <= q.feedUsd8 * maxDeviationBps, "HookProof: pool price too far from feed");

        // Feed: 8 decimals. ETH: 18. USDC: 6.
        q.amountIn = uint128(SWAP_USD8 * 1e18 / q.feedUsd8);
        q.minOutput = uint256(q.amountIn) * q.feedUsd8 / 1e20 * minOutputPct / 100;
        q.deadline = block.timestamp + DEADLINE;
    }

    function payoutSpec(address payer, Quote memory q) public pure returns (PayoutSpec memory) {
        return PayoutSpec({
            mode: 0,
            payer: payer,
            minOutput: q.minOutput,
            maxFeeBps: SPRAY_FEE_BPS,
            recipients: recipients(),
            values: shares()
        });
    }

    /// @notice SWAP_EXACT_IN_SINGLE (amountOutMinimum 0, hookData = PayoutSpec) then SETTLE_ALL ETH
    function payoutInputs(address payer, Quote memory q) public pure returns (bytes[] memory inputs) {
        bytes memory actions = abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams(poolKey(), true, q.amountIn, 0, abi.encode(payoutSpec(payer, q)))
        );
        params[1] = abi.encode(Currency.wrap(address(0)), uint256(q.amountIn));
        inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);
    }

    /// @notice SWAP_EXACT_IN_SINGLE (empty hookData) then SETTLE_ALL ETH then TAKE_ALL USDC to the sender
    function passThroughInputs(Quote memory q) public pure returns (bytes[] memory inputs) {
        bytes memory actions = abi.encodePacked(
            uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)
        );
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(IV4Router.ExactInputSingleParams(poolKey(), true, q.amountIn, uint128(q.minOutput), ""));
        params[1] = abi.encode(Currency.wrap(address(0)), uint256(q.amountIn));
        params[2] = abi.encode(Currency.wrap(USDC), q.minOutput);
        inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);
    }

    // ---------------------------------------------------------------- flows

    function _key() internal view returns (uint256 key) {
        key = vm.envUint("DEPLOYER_PRIVATE_KEY");
        require(vm.addr(key) == EXPECTED_SIGNER, "HookProof: unexpected signer");
    }

    struct Balances {
        address feeTo;
        uint256 fee;
        uint256 payer;
        uint256 hookUsdc;
        uint256 hookEth;
    }

    function _payout(address signer, uint256 key, bool useKey) internal returns (Sent memory s) {
        Quote memory q = payoutQuote();
        address[] memory rs = recipients();
        for (uint256 i; i < rs.length; ++i) {
            require(rs[i].code.length == 0, "HookProof: recipient has code");
            require(IERC20(USDC).balanceOf(rs[i]) == 0, "HookProof: recipient already funded");
        }
        require(signer.balance >= uint256(q.amountIn) + GAS_RESERVE, "HookProof: ETH short");
        Balances memory b = _balances(signer);
        _logQuote(q);

        s = _send(signer, key, useKey, q, payoutInputs(signer, q));

        _verifyPayout(signer, q, b);
    }

    function _balances(address signer) internal view returns (Balances memory b) {
        b.feeTo = ISprayView(SPRAY).feeRecipient();
        b.fee = IERC20(USDC).balanceOf(b.feeTo);
        b.payer = IERC20(USDC).balanceOf(signer);
        b.hookUsdc = IERC20(USDC).balanceOf(HOOK);
        b.hookEth = HOOK.balance;
    }

    /// @dev Read back: 50/30/20 of `total`, Spray's floored fee on `total`, at most 1 wei of remainder to the payer
    function _verifyPayout(address signer, Quote memory q, Balances memory b) internal view {
        address[] memory rs = recipients();
        uint256[3] memory r;
        for (uint256 i; i < 3; ++i) {
            r[i] = IERC20(USDC).balanceOf(rs[i]);
        }
        uint256 total = r[0] + r[1] + r[2];
        uint256 fee = IERC20(USDC).balanceOf(b.feeTo) - b.fee;
        uint256 remainder = IERC20(USDC).balanceOf(signer) - b.payer;
        require(r[0] == total * 5000 / 10_000 && r[1] == total * 3000 / 10_000, "HookProof: split is not 50/30/20");
        require(fee == total * SPRAY_FEE_BPS / 10_000, "HookProof: unexpected Spray fee");
        require(remainder <= 1, "HookProof: payer remainder above 1 wei");
        require(total + fee + remainder >= q.minOutput, "HookProof: output below minOutput");
        require(IERC20(USDC).balanceOf(HOOK) == b.hookUsdc && HOOK.balance == b.hookEth, "HookProof: hook kept funds");

        for (uint256 i; i < 3; ++i) {
            console2.log("recipient", rs[i], r[i]);
        }
        console2.log("Spray fee raw    ", fee);
        console2.log("payer remainder  ", remainder);
        console2.log("gross output raw ", total + fee + remainder);
        console2.log("hook USDC / ETH  ", IERC20(USDC).balanceOf(HOOK), HOOK.balance);
    }

    function _passThrough(address signer, uint256 key, bool useKey, uint64 expectedNonce)
        internal
        returns (Sent memory s)
    {
        require(vm.getNonce(signer) == expectedNonce, "HookProof: unexpected nonce (already sent?)");
        Quote memory q = passThroughQuote();
        require(signer.balance >= uint256(q.amountIn) + GAS_RESERVE, "HookProof: ETH short");
        uint256 before = IERC20(USDC).balanceOf(signer);
        _logQuote(q);

        s = _send(signer, key, useKey, q, passThroughInputs(q));

        uint256 received = IERC20(USDC).balanceOf(signer) - before;
        require(received >= q.minOutput, "HookProof: received below minimum");
        console2.log("USDC to signer raw", received);
    }

    function _send(address signer, uint256 key, bool useKey, Quote memory q, bytes[] memory inputs)
        internal
        returns (Sent memory s)
    {
        bytes memory commands = abi.encodePacked(V4_SWAP);
        bytes memory data = abi.encodeCall(IUniversalRouter.execute, (commands, inputs, q.deadline));

        // eth_estimateGas + 20%. See the header: SprayContract.sol:271/:281 need 150k gas before each transfer.
        s.gasEstimate = _estimateGas(signer, q.amountIn, data);
        s.gasLimit = s.gasEstimate * (100 + GAS_BUFFER_PCT) / 100;
        console2.log("eth_estimateGas  ", s.gasEstimate);
        console2.log("gas limit (+20%) ", s.gasLimit);
        console2.log("calldata bytes   ", data.length);

        if (useKey) vm.startBroadcast(key);
        else vm.startBroadcast(signer);
        IUniversalRouter(UNIVERSAL_ROUTER).execute{value: q.amountIn, gas: s.gasLimit}(commands, inputs, q.deadline);
        vm.stopBroadcast();
    }

    /// @notice eth_estimateGas from the RPC this script runs against, for the exact transaction to be sent
    /// @dev Virtual so a fork test, whose new pool exists only in local fork state, can substitute a search
    function _estimateGas(address from, uint256 value, bytes memory data) internal virtual returns (uint256) {
        string memory params = string.concat(
            '[{"from":"',
            vm.toString(from),
            '","to":"',
            vm.toString(UNIVERSAL_ROUTER),
            '","value":"',
            _hexQuantity(value),
            '","data":"',
            vm.toString(data),
            '"}]'
        );
        bytes memory result = vm.rpc("eth_estimateGas", params);
        require(result.length > 0 && result.length <= 32, "HookProof: bad eth_estimateGas result");
        uint256 gas;
        for (uint256 i; i < result.length; ++i) {
            gas = (gas << 8) | uint8(result[i]);
        }
        require(gas > 21_000, "HookProof: implausible gas estimate");
        return gas;
    }

    function _hexQuantity(uint256 value) internal pure returns (string memory) {
        if (value == 0) return "0x0";
        bytes memory digits = "0123456789abcdef";
        uint256 len;
        for (uint256 v = value; v != 0; v >>= 4) {
            ++len;
        }
        bytes memory out = new bytes(len + 2);
        out[0] = "0";
        out[1] = "x";
        for (uint256 i = len + 1; i >= 2; --i) {
            out[i] = digits[value & 0xf];
            value >>= 4;
        }
        return string(out);
    }

    function _logQuote(Quote memory q) internal pure {
        console2.log("Chainlink USD (8 dec)", q.feedUsd8);
        console2.log("pool USD (8 dec)     ", q.poolUsd8);
        console2.log("amountIn wei         ", q.amountIn);
        console2.log("minOutput raw        ", q.minOutput);
    }
}
