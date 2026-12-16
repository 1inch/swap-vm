// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { IAqua } from "@1inch/aqua/contracts/interfaces/IAqua.sol";

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";
import { IERC20, IWETH, SafeERC20 } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";

import { ISwapVM } from "../../interfaces/ISwapVM.sol";

import { ProtocolFeeLib } from "../../libs/ProtocolFee.sol";
import { SettleLib } from "../../libs/SettleLib.sol";
import { TakerTraits } from "../../libs/traits/TakerTraits.sol";
import { Encode } from "../../libs/utils/Encode.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context, ProtocolFee } from "../../libs/vm/VM.sol";

/// @notice AquaSettle settlement, settles an Aqua order through the maker's Aqua strategy
/// @dev Encoding: [uint8 flags][hooks section], the hooks section follows the arguments
///   flags: [bit _, bit _, bit allowZeroAmountIn, bit5 _], the same bits as SimpleSettle. The hooks section is
///   SettleLib's, `[uint8 0]` without hooks; the flags and the hook flags are always there
///   The first instruction of the program: loads the maker's Aqua balances, which reverts unless the maker shipped
///   the strategy, runs the rest of the program, then settles with the final amounts; a quote moves nothing. The taker pays `amountIn` of tokenIn into the maker's strategy (or has pushed it
///   there itself, unless it set `useTransferFromAndAquaPush`) and the tokenIn protocol fees; the maker's strategy
///   pays `amountOut` of tokenOut to the taker's `to` and the tokenOut protocol fees on top. The maker side goes
///   first unless the taker set `isFirstTransferFromTaker`
library AquaSettle {
    using CalldataParse for bytes;
    using CalldataCut for bytes;
    using SettleLib for Context;
    using SafeERC20 for IERC20;
    using SafeERC20 for IWETH;
    using ProtocolFeeLib for ProtocolFee;
    using OpcodeHeader for MemoryPtr;

    Opcode constant opcode = Opcode.AquaSettle;

    uint256 internal constant ARGS_SIZE = 1;

    /// @dev Aqua balance insufficient after taker pushed tokens
    error AquaBalanceInsufficientAfterTakerPush(uint256 balance, uint256 preBalance, uint256 amount);
    /// @dev Payment in native coin is unexpected
    error UnexpectedMsgValue();

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 2;
    }

    function build() internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf())).resolve();
    }

    function build(MemoryPtr ptrStart) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode).push(uint8(0)).push(uint8(0));
        ptrStart.patchLength(ptr);
    }

    /// @param allowZeroAmountIn Settle a swap with zero `amountIn`
    function build(bool allowZeroAmountIn) internal pure returns (bytes memory) {
        return build(allowZeroAmountIn, "");
    }

    /// @param allowZeroAmountIn Settle a swap with zero `amountIn`
    /// @param hooks The hooks section, see SettleLib.buildMakerHooks, empty without hooks
    function build(bool allowZeroAmountIn, bytes memory hooks) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(OpcodeHeader.sizeOf() + ARGS_SIZE + (hooks.length == 0 ? 1 : hooks.length)), allowZeroAmountIn, hooks).resolve();
    }

    function build(MemoryPtr ptrStart, bool allowZeroAmountIn, bytes memory hooks) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(Encode.bit(allowZeroAmountIn, 2));
        if (hooks.length > 0) ptr = ptr.pushMem(hooks);
        else ptr = ptr.push(uint8(0));
        ptrStart.patchLength(ptr);
    }

    function parse(bytes calldata args) internal pure returns (bool allowZeroAmountIn, bytes calldata makerHooks, uint256 hookFlags) {
        allowZeroAmountIn = args.at(0).asBool(2);
        makerHooks = args.slice(ARGS_SIZE);
        hookFlags = args.at(ARGS_SIZE).asU8();
    }

    /// @dev A taker that pushes tokenIn itself does it in its callbacks, all of which run after the balance read, so
    ///   that balance is the one before the swap
    /// @param aqua The router's Aqua, where the maker keeps the strategy balances
    /// @param weth The router's WETH, for native coin payments and unwrapping
    function exec(Context memory ctx, bytes calldata args, IAqua aqua, address weth) internal {
        ctx.chopTakerHooks();
        (ctx.swap.balanceIn, ctx.swap.balanceOut) = aqua.safeBalances(ctx.query.maker, address(this), ctx.query.orderHash, ctx.query.tokenIn, ctx.query.tokenOut);
        uint256 takerAmount = ctx.query.takerTraits.isExactIn() ? ctx.swap.amountIn : ctx.swap.amountOut;
        ctx.runLoop();
        TakerTraits takerTraits = ctx.query.takerTraits;
        (bool allowZeroAmountIn, bytes calldata makerHooks, uint256 hookFlags) = parse(args);
        require(ctx.swap.amountIn > 0 || allowZeroAmountIn, SettleLib.ZeroAmountInNotAllowed());
        takerTraits.validate(ctx.takerData(), takerAmount, ctx.swap.amountIn, ctx.swap.amountOut);
        if (ctx.vm.isStaticContext) return;
        bytes calldata takerHooks = ctx.getTakerHooks();
        require(msg.value == 0 || ctx.query.tokenIn == weth, SettleLib.MsgValueInvalidToken());
        bool unwrapTokenOut = takerTraits.shouldUnwrapWeth() && ctx.query.tokenOut == weth;

        uint256 originalAquaBalanceIn;
        if (!takerTraits.useTransferFromAndAquaPush()) {
            (originalAquaBalanceIn,) = aqua.rawBalances(ctx.query.maker, address(this), ctx.query.orderHash, ctx.query.tokenIn);
        }

        if (takerTraits.isFirstTransferFromTaker()) {
            _transferIn(ctx, makerHooks, aqua, hookFlags, takerHooks, originalAquaBalanceIn);
            _transferOut(ctx, makerHooks, aqua, hookFlags, takerHooks, unwrapTokenOut);
        } else {
            _transferOut(ctx, makerHooks, aqua, hookFlags, takerHooks, unwrapTokenOut);
            _transferIn(ctx, makerHooks, aqua, hookFlags, takerHooks, originalAquaBalanceIn);
        }
    }

    /// @dev The maker's strategy pays the tokenOut protocol fees and `amountOut` to the taker's `to`, unwrapped when
    ///   `unwrapWeth`, as the taker asked and tokenOut is WETH
    function _transferOut(Context memory ctx, bytes calldata makerHooks, IAqua aqua, uint256 hookFlags, bytes calldata takerHooks, bool unwrapWeth) private {
        ctx.preTransferOut(makerHooks, hookFlags, takerHooks);
        address tokenOut = ctx.query.tokenOut;
        uint256 amountOut = ctx.swap.amountOut;
        address to = ctx.query.takerTraits.to(ctx.takerData(), msg.sender);

        uint256 fee = _resolveOutFees(ctx, aqua);
        aqua.pull(ctx.query.maker, ctx.query.orderHash, tokenOut, amountOut, unwrapWeth ? address(this) : to);
        if (unwrapWeth) IWETH(tokenOut).safeWithdrawTo(amountOut, to);
        ctx.postTransferOut(makerHooks, hookFlags, takerHooks, fee);
    }

    /// @dev The taker pays `amountIn` into the maker's strategy and the tokenIn protocol fees out of it: pushes it through
    ///   the router from its wallet or in native coin, or has pushed it itself in its callback. Native coin pays only for
    ///   WETH tokenIn, `exec` has checked it. Zero `amountIn` moves nothing, the hooks still run with zero fee, attached native coin goes back
    function _transferIn(Context memory ctx, bytes calldata makerHooks, IAqua aqua, uint256 hookFlags, bytes calldata takerHooks, uint256 originalAquaBalanceIn) private {
        ctx.preTransferIn(makerHooks, hookFlags, takerHooks);
        address tokenIn = ctx.query.tokenIn;
        uint256 amountIn = ctx.swap.amountIn;
        uint256 fee;
        if (amountIn == 0) {
            if (msg.value > 0) SettleLib.sendEth(msg.sender, msg.value);
        } else {
            bool takerPushed = !ctx.query.takerTraits.useTransferFromAndAquaPush();
            require(!takerPushed || msg.value == 0, UnexpectedMsgValue());
            bool native = !takerPushed && SettleLib.acceptNativePayment(amountIn);

            if (takerPushed) _checkTakerPush(ctx, aqua, originalAquaBalanceIn);
            if (native) IWETH(tokenIn).safeDeposit(amountIn);
            if (!takerPushed && !native) IERC20(tokenIn).safeTransferFromUniversal(ctx.query.taker, address(this), amountIn, ctx.query.takerTraits.usePermit2());
            fee = _resolveInFees(ctx, aqua, takerPushed);
            uint256 amountInNet;
            unchecked { amountInNet = amountIn - fee; } // the fees FeeProtocol set never reach amountIn
            if (!takerPushed) IERC20(tokenIn).forceApprove(address(aqua), amountInNet);
            if (!takerPushed) aqua.push(ctx.query.maker, address(this), ctx.query.orderHash, tokenIn, amountInNet);
        }
        ctx.postTransferIn(makerHooks, hookFlags, takerHooks, fee);
    }

    /// @dev The maker's strategy pays the tokenOut protocol fees
    function _resolveOutFees(Context memory ctx, IAqua aqua) private returns (uint256 totalFee) {
        for (uint256 i = ctx.fee.countOut(); i > 0;) {
            address receiver; uint256 fee;
            unchecked {
                (receiver, fee) = ctx.fee.resolveOut(--i, ctx.swap.amountOut);
                totalFee += fee;
            }
            if (fee > 0) aqua.pull(ctx.query.maker, ctx.query.orderHash, ctx.query.tokenOut, fee, receiver);
        }
    }

    /// @dev The tokenIn protocol fees come out of the maker's strategy when the taker pushed there itself, out of the
    ///   router's balance otherwise
    function _resolveInFees(Context memory ctx, IAqua aqua, bool takerPushed) private returns (uint256 totalFee) {
        for (uint256 i = ctx.fee.countIn(); i > 0;) {
            address receiver; uint256 fee;
            unchecked {
                (receiver, fee) = ctx.fee.resolveIn(--i, ctx.swap.amountIn);
                totalFee += fee;
            }
            if (fee == 0) continue;
            if (takerPushed) aqua.pull(ctx.query.maker, ctx.query.orderHash, ctx.query.tokenIn, fee, receiver);
            else IERC20(ctx.query.tokenIn).safeTransfer(receiver, fee);
        }
    }

    /// @dev The taker has pushed at least `amountIn` into the maker's strategy in its callback
    function _checkTakerPush(Context memory ctx, IAqua aqua, uint256 originalAquaBalanceIn) private view {
        (uint256 balanceIn,) = aqua.rawBalances(ctx.query.maker, address(this), ctx.query.orderHash, ctx.query.tokenIn);
        uint256 amountIn = ctx.swap.amountIn;
        require(balanceIn >= originalAquaBalanceIn + amountIn, AquaBalanceInsufficientAfterTakerPush(balanceIn, originalAquaBalanceIn, amountIn));
    }
}
