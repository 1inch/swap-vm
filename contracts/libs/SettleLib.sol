// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataPtrLib } from "@1inch/solidity-utils/contracts/libraries/CalldataPtr.sol";
import { ECDSA } from "@1inch/solidity-utils/contracts/libraries/ECDSA.sol";
import { IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";

import { IMakerHooks } from "../interfaces/IMakerHooks.sol";
import { ITakerCallbacks } from "../interfaces/ITakerCallbacks.sol";

import { Context } from "./vm/VM.sol";

/// @title SettleLib
/// @notice What the settlements share: the maker hooks and the taker callbacks around their transfers, and native
///   coin payments
/// @dev Maker hooks come from the settlement arguments, the taker's hook and callback data from the taker hooks section
///   at the front of the taker arguments, which the settlement consumes first: `[uint8 count][uint16 end × count]
///   [slice × count]`, slots past `count` are empty, empty taker arguments carry no section. Slots 0-3 are the maker
///   hook phases, then PRE_TRANSFER_IN_CALLBACK and PRE_TRANSFER_OUT_CALLBACK; the callbacks are on by the taker traits.
///   The maker hooks section lies where the settlement puts it in its arguments, the settlement passes it in:
///   `[uint8 hookFlags][uint16 end × 4][slice × 4]`, or `[uint8 0]` without hooks. Bit `i` of `hookFlags` enables the hook
///   of phase `i` (PRE_TRANSFER_IN, POST_TRANSFER_IN, PRE_TRANSFER_OUT, POST_TRANSFER_OUT), bit `4 + i` says its slice
///   starts with the 20-byte target; without it the maker is called. Slice `i` is `[target?][hook data]`, each end
///   counted from the start of the slices. The hooks are read from the section when called, nothing is copied or
///   registered
library SettleLib {
    using ECDSA for address;
    using CalldataCut for bytes;
    using SafeCast for uint256;

    uint256 internal constant PRE_TRANSFER_IN = 0;
    uint256 internal constant POST_TRANSFER_IN = 1;
    uint256 internal constant PRE_TRANSFER_OUT = 2;
    uint256 internal constant POST_TRANSFER_OUT = 3;
    uint256 internal constant PRE_TRANSFER_IN_CALLBACK = 4;
    uint256 internal constant PRE_TRANSFER_OUT_CALLBACK = 5;

    uint256 private constant _HOOK_PHASES = 4;
    uint256 private constant _HOOK_PHASES_MASK = 0x0f;

    /// @dev Cannot pay with native coin for other token than WETH
    error MsgValueInvalidToken();
    /// @dev Attached native coin does not cover amountIn fully
    error NotEnoughMsgValueAttached();
    /// @dev Native coin transfer failed
    error EthTransferFailed();
    /// @dev The maker did not sign the order
    error BadSignature(address maker, bytes32 orderHash, bytes signature);
    /// @dev The swap settles zero `amountIn` and the order does not allow it
    error ZeroAmountInNotAllowed();
    /// @dev A target or data for a maker hook phase the mask does not enable
    error MakerHooksDisabledPhase(uint256 phase);
    /// @dev The taker hooks section runs past the taker arguments
    error TakerHooksExceedArgs();

    /// @notice The maker hooks section for the settlement arguments
    /// @param mask Bit `i` enables the hook of phase `i`
    /// @param targets The contract called per phase, zero for the maker itself
    /// @param data The maker's data per phase
    function buildMakerHooks(uint8 mask, address[4] memory targets, bytes[4] memory data) internal pure returns (bytes memory) {
        if (mask == 0) return abi.encodePacked(uint8(0));
        uint256 flags = mask & _HOOK_PHASES_MASK;
        bytes memory ends;
        bytes memory slices;
        uint256 end;
        for (uint256 i = 0; i < 4; i++) {
            bool enabled = mask & (1 << i) != 0;
            require(enabled || (targets[i] == address(0) && data[i].length == 0), MakerHooksDisabledPhase(i));
            bytes memory slice = data[i];
            if (targets[i] != address(0)) {
                slice = abi.encodePacked(targets[i], data[i]);
                flags |= 16 << i;
            }
            end += slice.length;
            ends = abi.encodePacked(ends, end.toUint16());
            slices = abi.encodePacked(slices, slice);
        }
        return abi.encodePacked(uint8(flags), ends, slices);
    }

    /// @notice The taker hooks section for the front of the taker arguments, `[uint8 0]` without data
    /// @param data The taker's data per slot: the maker hook phases, then PRE_TRANSFER_IN_CALLBACK and
    ///   PRE_TRANSFER_OUT_CALLBACK
    function buildTakerHooks(bytes[6] memory data) internal pure returns (bytes memory) {
        uint256 count = data.length;
        while (count > 0 && data[count - 1].length == 0) count--;
        bytes memory ends;
        bytes memory slices;
        uint256 end;
        for (uint256 i = 0; i < count; i++) {
            end += data[i].length;
            ends = abi.encodePacked(ends, end.toUint16());
            slices = abi.encodePacked(slices, data[i]);
        }
        return abi.encodePacked(uint8(count), ends, slices);
    }

    /// @notice Consumes the taker hooks section from the front of the taker arguments, empty taker arguments carry none
    /// @dev The settlement is the first instruction, so the section lies at the start of the taker's instructions
    ///   arguments, where `takerHookData` finds it again
    function chopTakerHooks(Context memory ctx) internal pure {
        bytes calldata takerArgs = ctx.takerArgs();
        uint256 length;
        assembly ("memory-safe") {
            if takerArgs.length {
                let count := byte(0, calldataload(takerArgs.offset))
                length := add(1, shl(1, count))
                if count { length := add(length, shr(240, calldataload(add(takerArgs.offset, sub(length, 2))))) }
            }
        }
        ctx.vm.takerArgsPtr = CalldataPtrLib.from(takerArgs.slice(length, TakerHooksExceedArgs.selector));
    }

    /// @notice The taker hooks section `chopTakerHooks` consumed, for after the program: it lies at the start of the
    ///   taker's instructions arguments
    function getTakerHooks(Context memory ctx) internal pure returns (bytes calldata) {
        return ctx.query.takerTraits.instructionsArgsUnchecked();
    }

    /// @notice The taker's data of `slot` in the taker hooks section `section`, empty when the section has none
    /// @dev Reads the section unchecked: `chopTakerHooks` has checked it fits, the rest is the taker's own data
    function takerHookData(bytes calldata section, uint256 slot) internal pure returns (bytes calldata) {
        uint256 ends;
        uint256 count;
        assembly ("memory-safe") {
            ends := add(section.offset, 1)
            if section.length { count := byte(0, calldataload(section.offset)) }
        }
        return _getSlice(ends, count, slot);
    }

    /// @notice Reverts unless the maker signed the order hash, by ECDSA or ERC-1271
    function checkSignature(address maker, bytes32 orderHash, bytes calldata signature) internal view {
        require(maker.recoverOrIsValidSignature(orderHash, signature), BadSignature(maker, orderHash, signature));
    }

    /// @notice Takes `amount` of native coin attached to the swap and refunds the rest
    /// @return Whether the taker pays in native coin
    function acceptNativePayment(uint256 amount) internal returns (bool) {
        if (msg.value == 0) return false;
        require(msg.value >= amount, NotEnoughMsgValueAttached());

        uint256 remaining;
        unchecked { remaining = msg.value - amount; }
        if (remaining > 0) sendEth(msg.sender, remaining);
        return true;
    }

    function sendEth(address to, uint256 amount) internal {
        (bool success, ) = to.call{ value: amount }("");
        require(success, EthTransferFailed());
    }

    /// @param makerHooks The maker hooks section
    /// @param hookFlags Its first byte, the settlement reads it once
    /// @param takerHooks The taker hooks section, see `getTakerHooks`
    function preTransferIn(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks) internal {
        if (_hasHook(hookFlags, PRE_TRANSFER_IN)) {
            (address target, bytes calldata makerHookData) = _getMakerHook(makerHooks, hookFlags, PRE_TRANSFER_IN);
            IMakerHooks(target == address(0) ? ctx.query.maker : target).preTransferIn(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, ctx.query.orderHash, makerHookData, takerHookData(takerHooks, PRE_TRANSFER_IN));
        }
        if (ctx.query.takerTraits.hasPreTransferInCallback()) {
            ITakerCallbacks(ctx.query.taker).preTransferInCallback(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, ctx.query.orderHash, takerHookData(takerHooks, PRE_TRANSFER_IN_CALLBACK));
        }
    }

    /// @param makerHooks The maker hooks section
    /// @param hookFlags Its first byte, the settlement reads it once
    /// @param takerHooks The taker hooks section, see `getTakerHooks`
    function postTransferIn(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks, uint256 fee) internal {
        if (!_hasHook(hookFlags, POST_TRANSFER_IN)) return;
        (address target, bytes calldata makerHookData) = _getMakerHook(makerHooks, hookFlags, POST_TRANSFER_IN);
        IMakerHooks(target == address(0) ? ctx.query.maker : target).postTransferIn(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, fee, ctx.query.orderHash, makerHookData, takerHookData(takerHooks, POST_TRANSFER_IN));
    }

    /// @param makerHooks The maker hooks section
    /// @param hookFlags Its first byte, the settlement reads it once
    /// @param takerHooks The taker hooks section, see `getTakerHooks`
    function preTransferOut(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks) internal {
        if (_hasHook(hookFlags, PRE_TRANSFER_OUT)) {
            (address target, bytes calldata makerHookData) = _getMakerHook(makerHooks, hookFlags, PRE_TRANSFER_OUT);
            IMakerHooks(target == address(0) ? ctx.query.maker : target).preTransferOut(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, ctx.query.orderHash, makerHookData, takerHookData(takerHooks, PRE_TRANSFER_OUT));
        }
        if (ctx.query.takerTraits.hasPreTransferOutCallback()) {
            ITakerCallbacks(ctx.query.taker).preTransferOutCallback(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, ctx.query.orderHash, takerHookData(takerHooks, PRE_TRANSFER_OUT_CALLBACK));
        }
    }

    /// @param makerHooks The maker hooks section
    /// @param hookFlags Its first byte, the settlement reads it once
    /// @param takerHooks The taker hooks section, see `getTakerHooks`
    function postTransferOut(Context memory ctx, bytes calldata makerHooks, uint256 hookFlags, bytes calldata takerHooks, uint256 fee) internal {
        if (!_hasHook(hookFlags, POST_TRANSFER_OUT)) return;
        (address target, bytes calldata makerHookData) = _getMakerHook(makerHooks, hookFlags, POST_TRANSFER_OUT);
        IMakerHooks(target == address(0) ? ctx.query.maker : target).postTransferOut(ctx.query.maker, ctx.query.taker, ctx.query.tokenIn, ctx.query.tokenOut, ctx.swap.amountIn, ctx.swap.amountOut, fee, ctx.query.orderHash, makerHookData, takerHookData(takerHooks, POST_TRANSFER_OUT));
    }

    /// @dev Whether `hookFlags` enable the maker hook of `phase`
    function _hasHook(uint256 hookFlags, uint256 phase) private pure returns (bool) {
        return (hookFlags >> phase) & 1 != 0;
    }

    /// @dev The maker hook of `phase` in the section `makerHooks`, which `hookFlags` enable. Reads the section unchecked:
    ///   the maker signs or ships it
    /// @return target The contract to call, zero without a target: the maker is called then
    /// @return hookData The maker's data for the hook
    function _getMakerHook(bytes calldata makerHooks, uint256 hookFlags, uint256 phase) private pure returns (address target, bytes calldata hookData) {
        uint256 ends;
        assembly ("memory-safe") { ends := add(makerHooks.offset, 1) }
        hookData = _getSlice(ends, _HOOK_PHASES, phase);
        if (_hasHook(hookFlags, _HOOK_PHASES + phase)) {
            assembly ("memory-safe") {
                target := shr(96, calldataload(hookData.offset))
                hookData.offset := add(hookData.offset, 20)
                hookData.length := sub(hookData.length, 20)
            }
        }
    }

    /// @dev Slice `slot` of the `[uint16 end × count][slice × count]` table at calldata offset `ends`, each end counted
    ///   from the start of the slices; empty past `count`. Unchecked, the callers say why it is safe
    function _getSlice(uint256 ends, uint256 count, uint256 slot) private pure returns (bytes calldata data) {
        assembly ("memory-safe") {
            data.offset := ends
            data.length := 0
            if lt(slot, count) {
                let start := 0
                if slot { start := shr(240, calldataload(add(ends, shl(1, sub(slot, 1))))) }
                data.offset := add(add(ends, shl(1, count)), start)
                data.length := sub(shr(240, calldataload(add(ends, shl(1, slot)))), start)
            }
        }
    }
}
