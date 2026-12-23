// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";
import { IERC20, IWETH, SafeERC20 } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";

import { EIP8141SignatureVerifier } from "../../extensions/EIP8141SignatureVerifier.sol";
import { ISwapVM } from "../../interfaces/ISwapVM.sol";

import { ProtocolFeeLib } from "../../libs/ProtocolFee.sol";
import { SettleLib } from "../../libs/SettleLib.sol";
import { TakerTraits } from "../../libs/traits/TakerTraits.sol";
import { Encode } from "../../libs/utils/Encode.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context, ProtocolFee } from "../../libs/vm/VM.sol";

/// @dev Registration and settlement use the same registry. Aqua-only routers need no registry.
abstract contract SignedOrder is EIP8141SignatureVerifier {
    function _checkSignature(address maker, bytes32 orderHash, bytes calldata signature) internal view {
        require(_verifySignature(maker, orderHash, signature), SettleLib.BadSignature(maker, orderHash, signature));
    }
}

/// @notice SimpleSettle settlement, settles a signed order from the maker's and the taker's wallets
/// @dev Encoding: [uint8 flags][address receiver if hasReceiver][hooks section]; no receiver means the maker.
///   flags: [bit unwrap, bit usePermit2, bit allowZeroAmountIn, bit hasReceiver, bit4 _]. The hooks section is
///   SettleLib's and follows the arguments, `[uint8 0]` without hooks; the flags and the hook flags are always there
///   The first instruction of the program: runs the rest of the program, then settles with the final amounts; a
///   quote moves nothing. Checks the maker signature before the program, a quote skips it; the taker pays `amountIn` of tokenIn, the tokenIn
///   protocol fees out of it and the rest to the maker's receiver; the maker pays `amountOut` of tokenOut to the
///   taker's `to` and the tokenOut protocol fees on top. The maker side goes first unless the taker set
///   `isFirstTransferFromTaker`
library SimpleSettle {
    using CalldataParse for bytes;
    using CalldataCut for bytes;
    using SettleLib for Context;
    using SafeERC20 for IERC20;
    using SafeERC20 for IWETH;
    using ProtocolFeeLib for ProtocolFee;
    using OpcodeHeader for MemoryPtr;

    Opcode constant opcode = Opcode.SimpleSettle;

    uint256 internal constant ARGS_SIZE = 1;
    uint256 internal constant RECEIVER_SIZE = 20;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 2;
    }

    /// @param receiver The maker's receiver of tokenIn, zero for the maker itself, which takes no space
    /// @param hooks The hooks section, see SettleLib.buildMakerHooks, empty without hooks
    function sizeOf(address receiver, bytes memory hooks) internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + ARGS_SIZE + (hooks.length == 0 ? 1 : hooks.length) + (receiver != address(0) ? RECEIVER_SIZE : 0);
    }

    function build() internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf())).resolve();
    }

    function build(MemoryPtr ptrStart) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode).push(uint8(0)).push(uint8(0));
        ptrStart.patchLength(ptr);
    }

    /// @param unwrap Unwrap WETH tokenIn to the maker's receiver
    /// @param usePermit2 Take the maker's tokenOut through Permit2
    /// @param allowZeroAmountIn Settle a swap with zero `amountIn`
    /// @param receiver The maker's receiver of tokenIn, zero for the maker itself
    function build(bool unwrap, bool usePermit2, bool allowZeroAmountIn, address receiver) internal pure returns (bytes memory) {
        return build(unwrap, usePermit2, allowZeroAmountIn, receiver, "");
    }

    /// @param hooks The hooks section, see SettleLib.buildMakerHooks, empty without hooks
    function build(bool unwrap, bool usePermit2, bool allowZeroAmountIn, address receiver, bytes memory hooks) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf(receiver, hooks)), unwrap, usePermit2, allowZeroAmountIn, receiver, hooks).resolve();
    }

    function build(
        MemoryPtr ptrStart,
        bool unwrap,
        bool usePermit2,
        bool allowZeroAmountIn,
        address receiver,
        bytes memory hooks
    ) internal pure returns (MemoryPtr ptr) {
        bool hasReceiver = receiver != address(0);
        uint8 flags = Encode.bit(unwrap, 0) |
            Encode.bit(usePermit2, 1) |
            Encode.bit(allowZeroAmountIn, 2) |
            Encode.bit(hasReceiver, 3);

        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(flags);
        if (hasReceiver) ptr = ptr.push(receiver);
        if (hooks.length > 0) ptr = ptr.pushMem(hooks);
        else ptr = ptr.push(uint8(0));
        ptrStart.patchLength(ptr);
    }

    /// @dev `receiver` is zero when the arguments carry none, the maker receives then
    function parse(bytes calldata args) internal pure returns (bool unwrap, bool makerUsePermit2, bool allowZeroAmountIn, address receiver, bytes calldata makerHooks, uint256 hookFlags) {
        unwrap = args.at(0).asBool(0);
        makerUsePermit2 = args.at(0).asBool(1);
        allowZeroAmountIn = args.at(0).asBool(2);
        bool hasReceiver = args.at(0).asBool(3);
        if (hasReceiver) receiver = args.at(ARGS_SIZE).asAddress();
        uint256 argsLength = hasReceiver ? ARGS_SIZE + RECEIVER_SIZE : ARGS_SIZE;
        makerHooks = args.slice(argsLength);
        hookFlags = args.at(argsLength).asU8();
    }

    /// @param weth The router's WETH, for native coin payments and unwrapping
    function exec(
        Context memory ctx,
        bytes calldata args,
        address weth,
        function(address, bytes32, bytes calldata) internal view checkSignature
    ) internal {
        ctx.chopTakerHooks();
        if (!ctx.vm.isStaticContext) checkSignature(ctx.query.maker, ctx.query.orderHash, ctx.query.takerTraits.signature(ctx.takerData()));
        uint256 takerAmount = ctx.query.takerTraits.isExactIn() ? ctx.swap.amountIn : ctx.swap.amountOut;
        ctx.runLoop();
        TakerTraits takerTraits = ctx.query.takerTraits;
        (bool unwrap, bool makerUsePermit2, bool allowZeroAmountIn, address receiver, bytes calldata makerHooks, uint256 hookFlags) = parse(args);
        require(ctx.swap.amountIn > 0 || allowZeroAmountIn, SettleLib.ZeroAmountInNotAllowed());
        takerTraits.validate(ctx.takerData(), takerAmount, ctx.swap.amountIn, ctx.swap.amountOut);
        if (ctx.vm.isStaticContext) return;
        bytes calldata takerHooks = ctx.getTakerHooks();
        require(msg.value == 0 || ctx.query.tokenIn == weth, SettleLib.MsgValueInvalidToken());
        if (receiver == address(0)) receiver = ctx.query.maker;

        bool unwrapTokenIn = unwrap && ctx.query.tokenIn == weth;
        bool unwrapTokenOut = takerTraits.shouldUnwrapWeth() && ctx.query.tokenOut == weth;

        if (takerTraits.isFirstTransferFromTaker()) {
            _transferIn(ctx, makerHooks, hookFlags, takerHooks, unwrapTokenIn, receiver);
            _transferOut(ctx, makerHooks, hookFlags, takerHooks, unwrapTokenOut, makerUsePermit2);
        } else {
            _transferOut(ctx, makerHooks, hookFlags, takerHooks, unwrapTokenOut, makerUsePermit2);
            _transferIn(ctx, makerHooks, hookFlags, takerHooks, unwrapTokenIn, receiver);
        }
    }

    /// @dev The maker pays the tokenOut protocol fees and `amountOut` to the taker's `to`, unwrapped when `unwrapWeth`, as
    ///   the taker asked and tokenOut is WETH
    function _transferOut(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks, bool unwrapWeth, bool makerUsePermit2) private {
        ctx.preTransferOut(makerHooks, hookFlags, takerHooks);

        uint256 amountOut = ctx.swap.amountOut;
        address to = ctx.query.takerTraits.to(ctx.takerData(), msg.sender);
        uint256 fee = _resolveOutFees(ctx, makerUsePermit2);

        IERC20(ctx.query.tokenOut).safeTransferFromUniversal(ctx.query.maker, unwrapWeth ? address(this) : to, amountOut, makerUsePermit2);
        if (unwrapWeth) IWETH(ctx.query.tokenOut).safeWithdrawTo(amountOut, to);

        ctx.postTransferOut(makerHooks, hookFlags, takerHooks, fee);
    }

    /// @dev The taker pays the tokenIn protocol fees out of `amountIn` and the rest to the maker's receiver, from its
    ///   wallet or in native coin, unwrapped when `unwrapWeth`, as the maker asked and tokenIn is WETH. Native coin pays
    ///   only for WETH tokenIn, `exec` has checked it. Zero `amountIn` moves nothing, the hooks still run with zero fee,
    ///   attached native coin goes back
    function _transferIn(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks, bool unwrapWeth, address receiver) private {
        ctx.preTransferIn(makerHooks, hookFlags, takerHooks);

        uint256 amountIn = ctx.swap.amountIn;
        uint256 fee;
        if (amountIn == 0) {
            if (msg.value > 0) SettleLib.sendEth(msg.sender, msg.value);
        } else {
            bool native = SettleLib.acceptNativePayment(amountIn);
            if (native) IWETH(ctx.query.tokenIn).safeDeposit(amountIn);
            fee = _resolveInFees(ctx, native);

            _transferFromTaker(ctx, native, unwrapWeth ? address(this) : receiver, amountIn - fee);
            if (unwrapWeth) IWETH(ctx.query.tokenIn).safeWithdrawTo(amountIn - fee, receiver);
        }

        ctx.postTransferIn(makerHooks, hookFlags, takerHooks, fee);
    }

    function _resolveOutFees(Context memory ctx, bool makerUsePermit2) private returns (uint256 totalFee) {
        for (uint256 i = ctx.fee.countOut(); i > 0;) {
            address receiver; uint256 fee;
            unchecked {
                (receiver, fee) = ctx.fee.resolveOut(--i, ctx.swap.amountOut);
                totalFee += fee;
            }
            if (fee > 0) IERC20(ctx.query.tokenOut).safeTransferFromUniversal(ctx.query.maker, receiver, fee, makerUsePermit2);
        }
    }

    function _resolveInFees(Context memory ctx, bool native) private returns (uint256 totalFee) {
        for (uint256 i = ctx.fee.countIn(); i > 0;) {
            address receiver; uint256 fee;
            unchecked {
                (receiver, fee) = ctx.fee.resolveIn(--i, ctx.swap.amountIn);
                totalFee += fee;
            }
            _transferFromTaker(ctx, native, receiver, fee);
        }
    }

    /// @dev The taker pays `amount` of tokenIn to `to`: from the router's balance after a native coin payment, from its
    ///   wallet otherwise
    function _transferFromTaker(Context memory ctx, bool native, address to, uint256 amount) private {
        if (amount == 0 || (native && to == address(this))) return;
        if (native) IERC20(ctx.query.tokenIn).safeTransfer(to, amount);
        else IERC20(ctx.query.tokenIn).safeTransferFromUniversal(ctx.query.taker, to, amount, ctx.query.takerTraits.usePermit2());
    }
}
