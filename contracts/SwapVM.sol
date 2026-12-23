// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity 0.8.30 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { CalldataPtrLib } from "@1inch/solidity-utils/contracts/libraries/CalldataPtr.sol";

import { ISwapVM } from "./interfaces/ISwapVM.sol";

import { FeeMetaLib, FeeReceiverLib } from "./libs/ProtocolFee.sol";
import { ReentrancyProtection } from "./libs/ReentrancyProtection.sol";
import { MakerTraitsLib } from "./libs/traits/MakerTraits.sol";
import { TakerTraits, TakerTraitsLib } from "./libs/traits/TakerTraits.sol";
import { Context, ProtocolFee, SwapQuery, SwapRegisters, VM } from "./libs/vm/VM.sol";

/// @title SwapVM
/// @notice Virtual machine for executing programmable token swap strategies from bytecode
/// @dev Abstract contract that must be inherited by routers defining instruction sets. It has no external entry
///   points: the router exposes `quote` and `swap` over `_quote` and `_swap` and brings everything around the swap:
///   order hashing and authorization, the opcode set, admin (pausing included), native coin and permit support
abstract contract SwapVM {
    /// @notice Emitted when a swap is successfully executed
    /// @param orderHash Unique identifier for the order
    /// @param maker Address of the liquidity provider
    /// @param taker Address that executed the swap
    /// @param tokenIn Input token address
    /// @param tokenOut Output token address
    /// @param amountIn Input token amount
    /// @param amountOut Output token amount
    event Swapped(
        bytes32 orderHash,
        address maker,
        address taker,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOut
    );

    /// @dev Computes the swap amounts in a static context: the settlement moves nothing and the stateful instructions
    ///   skip their writes. The router exposes it, meant to be called in a static call
    function _quote(
        ISwapVM.Order calldata order,
        uint256 amount,
        bytes calldata takerTraitsAndData
    ) internal returns (uint256 amountIn, uint256 amountOut, bytes32 orderHash) {
        orderHash = hash(order);
        bytes calldata orderData = order.data;

        (TakerTraits takerTraits, bytes calldata takerData) = TakerTraitsLib.parse(takerTraitsAndData);
        bool isExactIn = takerTraits.isExactIn();

        address tokenIn;
        address tokenOut;
        if (takerTraits.isAToB()) (tokenIn, tokenOut) = MakerTraitsLib.tokens(orderData);
        else (tokenOut, tokenIn) = MakerTraitsLib.tokens(orderData);

        Context memory ctx = Context({
            vm: VM({
                isStaticContext: true,
                nextPC: 0,
                eip712DomainSeparator: bytes32(0),
                programPtr: CalldataPtrLib.from(MakerTraitsLib.program(orderData)),
                takerArgsPtr: CalldataPtrLib.from(takerTraits.instructionsArgs(takerData)),
                dispatch: _dispatch
            }),
            query: SwapQuery({
                orderHash: orderHash,
                maker: order.maker,
                taker: msg.sender,
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                takerTraits: takerTraits
            }),
            swap: SwapRegisters({
                balanceIn: 0,
                balanceOut: 0,
                amountIn: isExactIn ? amount : 0,
                amountOut: isExactIn ? 0 : amount,
                surcharge: 0
            }),
            fee: ProtocolFee({
                meta: FeeMetaLib.init(),
                receivers: FeeReceiverLib.init(),
                surplusEstimation: 0
            })
        });

        _settle(ctx);
        (amountIn, amountOut) = (ctx.swap.amountIn, ctx.swap.amountOut);
    }

    /// @dev Executes the swap under the per-order reentrancy lock and emits `Swapped`; the router exposes it
    function _swap(
        ISwapVM.Order calldata order,
        uint256 amount,
        bytes calldata takerTraitsAndData
    ) internal returns (uint256 amountIn, uint256 amountOut, bytes32 orderHash) {
        orderHash = hash(order);
        bytes calldata orderData = order.data;
        ReentrancyProtection.acquire(orderHash);

        (TakerTraits takerTraits, bytes calldata takerData) = TakerTraitsLib.parse(takerTraitsAndData);
        bool isExactIn = takerTraits.isExactIn();

        address tokenIn;
        address tokenOut;
        if (takerTraits.isAToB()) (tokenIn, tokenOut) = MakerTraitsLib.tokens(orderData);
        else (tokenOut, tokenIn) = MakerTraitsLib.tokens(orderData);

        Context memory ctx = Context({
            vm: VM({
                isStaticContext: false,
                nextPC: 0,
                eip712DomainSeparator: bytes32(0),
                programPtr: CalldataPtrLib.from(MakerTraitsLib.program(orderData)),
                takerArgsPtr: CalldataPtrLib.from(takerTraits.instructionsArgs(takerData)),
                dispatch: _dispatch
            }),
            query: SwapQuery({
                orderHash: orderHash,
                maker: order.maker,
                taker: msg.sender,
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                takerTraits: takerTraits
            }),
            swap: SwapRegisters({
                balanceIn: 0,
                balanceOut: 0,
                amountIn: isExactIn ? amount : 0,
                amountOut: isExactIn ? 0 : amount,
                surcharge: 0
            }),
            fee: ProtocolFee({
                meta: FeeMetaLib.init(),
                receivers: FeeReceiverLib.init(),
                surplusEstimation: 0
            })
        });

        _settle(ctx);
        (amountIn, amountOut) = (ctx.swap.amountIn, ctx.swap.amountOut);

        ReentrancyProtection.release(orderHash);
        emit Swapped(orderHash, ctx.query.maker, msg.sender, ctx.query.tokenIn, ctx.query.tokenOut, amountIn, amountOut);
    }

    /// @notice Unique hash of an order, each router hashes the orders it settles
    function hash(ISwapVM.Order calldata order) public view virtual returns (bytes32);

    /// @dev Override in the opcode set to directly dispatch an opcode at specified index
    function _dispatch(Context memory ctx, uint256 opcode, bytes calldata args) internal virtual;

    /// @dev Override in the router to dispatch the settlement the program starts with to the opcode set: it authorizes
    ///   the order, runs the rest of the program and, in a swap, moves the funds with the final amounts; reverts on a
    ///   settlement the set does not support
    function _settle(Context memory ctx) internal virtual;
}
