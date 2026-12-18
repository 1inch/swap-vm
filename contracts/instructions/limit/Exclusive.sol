// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";
import { ECDSA } from "@1inch/solidity-utils/contracts/libraries/ECDSA.sol";

import { StorageSlots } from "../../libs/StorageSlots.sol";
import { Encode } from "../../libs/utils/Encode.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice Exclusive taker order execution with authority-signed amountIn and amountOut bounds
/// @dev Encoding: [uint16 nextPC, uint8 flags(bit0: sell, bit1: direction), uint40 exclusivityDeadline, address authority]
/// @dev Taker args: Option<[uint40 fillDeadline, uint64 nonce, uint256 quotedAmount, uint256 takerAmount, bytes64 signature]>
///   Leading byte is `0x00` for None (no payload) or non-zero for Some (followed by 141 bytes).
///   `quotedAmount` is the signed bound (`quotedAmountIn` when `sell == true`, `quotedAmountOut` when `sell == false`).
///   `takerAmount` is the swap side not supplied in `swap(amount)` (`amountOut` for `isExactIn`, `amountIn` for `exactOut`).
///   Any `nonce != FULL_FILL_RESERVED_NONCE` is invalidated in the authority's bitmap to prevent replay attacks.
/// @dev This opcode sets `amountIn` and `amountOut` directly, expecting no pricing opcodes in the exclusive branch.
library Exclusive {
    using OpcodeHeader for MemoryPtr;
    using CalldataCut for bytes;
    using CalldataParse for bytes;
    using ECDSA for address;

    /// @dev Taker provided no exclusive payload while `block.timestamp <= exclusivityDeadline`
    error ExclusiveSignatureRequired();
    /// @dev Authority signature expired (`block.timestamp > fillDeadline`) while `block.timestamp <= exclusivityDeadline`
    error ExclusiveSignatureExpired();
    /// @dev Swap direction `(tokenIn < tokenOut)` does not match the encoded `direction` flag
    error ExclusiveDirectionMismatch();
    /// @dev Taker `amountIn` is strictly less than authority-signed `quotedAmountIn` on a sell order
    error ExclusiveAmountInWorseThanQuoted();
    /// @dev Taker `amountOut` is strictly greater than authority-signed `quotedAmountOut` on a buy order
    error ExclusiveAmountOutWorseThanQuoted();
    /// @dev EIP-712 signature does not verify against the encoded `authority`
    error ExclusiveInvalidAuthoritySignature();
    /// @dev Reserved `FULL_FILL_RESERVED_NONCE` (0) used for a fill whose amount does not equal the full order balance
    error ExclusivePartialFillWithZeroNonce();
    /// @dev Nonce bit is already set in `authority`'s replay-protection bitmap
    error ExclusiveFillReplayDetected();

    Opcode constant opcode = Opcode.Exclusive;

    /// @dev Skips replay protection for exclusive execution (reserved for 100% fills)
    uint64 constant FULL_FILL_RESERVED_NONCE = 0;

    /// @notice EIP-712 typehash for Exclusive struct
    bytes32 public constant EXCLUSIVE_TYPEHASH = keccak256(
        "Exclusive("
            "bytes32 orderHash,"
            "address taker,"                     // authorized taker allowed to execute this quote
            "uint40 fillDeadline,"               // Inclusive timestamp after which this signature expires
            "uint64 nonce,"                      // Anti-replay nonce (zero nonce reserved for 100% fills)
            "uint256 amountIn,uint256 amountOut" // Min rate for the exclusive fill (taker may improve the non-invalidated side)
        ")"
    );

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 28;
    }

    function build(
        uint16 nextPC, bool sell, address tokenIn, address tokenOut, uint40 exclusivityDeadline, address authority
    ) internal pure returns (bytes memory) {
        return build(nextPC, sell, tokenIn < tokenOut, exclusivityDeadline, authority);
    }

    function build(
        uint16 nextPC, bool sell, bool direction, uint40 exclusivityDeadline, address authority
    ) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), nextPC, sell, direction, exclusivityDeadline, authority).resolve();
    }

    function build(
        MemoryPtr ptrStart, uint16 nextPC, bool sell, bool direction, uint40 exclusivityDeadline, address authority
    ) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart
            .pushHeader(opcode)
            .push(nextPC, 2)
            .push(Encode.bit(sell, 0) | Encode.bit(direction, 1))
            .push(exclusivityDeadline, 5)
            .push(authority);
        ptrStart.patchLength(ptr);
    }

    function patchNextPC(MemoryPtr ptrStart, uint16 nextPC) internal pure {
        ptrStart.skip(OpcodeHeader.sizeOf()).patch(nextPC, 2);
    }

    function parse(bytes calldata args) internal pure returns (
        uint16 nextPC, bool sell, bool direction, uint40 exclusivityDeadline, address authority
    ) {
        nextPC = args.at(0).asU16();
        sell = args.at(2).asBool(0);
        direction = args.at(2).asBool(1);
        exclusivityDeadline = args.at(3).asU40();
        authority = args.at(8).asAddress();
    }

    function parseTakerArgs(bytes calldata args) internal pure returns (
        uint40 fillDeadline, uint64 nonce, uint256 quotedAmount, uint256 takerAmount, bytes calldata authoritySig
    ) {
        fillDeadline = args.at(0).asU40();
        nonce = args.at(5).asU64();
        quotedAmount = args.at(13).asU256();
        takerAmount = args.at(45).asU256();
        authoritySig = args.slice(77);
    }

    struct Storage {
        mapping(address authority => mapping(uint256 slotIndex => uint256)) bitmap;
    }

    function store() internal pure returns (Storage storage $) {
        bytes32 slot = StorageSlots.Exclusive;
        assembly ("memory-safe") { $.slot := slot }
    }

    function bitmapPosition(uint64 nonce) internal pure returns (uint256 slot, uint256 bit) {
        slot = nonce >> 8;
        bit = 1 << (nonce & 0xff);
    }

    function exec(Context memory ctx, bytes calldata args) internal {
        (uint16 nextPC, bool sell, bool direction, uint40 exclusivityDeadline, address authority) = parse(args);
        require(direction == (ctx.query.tokenIn < ctx.query.tokenOut), ExclusiveDirectionMismatch());

        if (ctx.chopTakerArgs(1).at(0).asU8() == 0) { /* no exclusive taker arguments */
            if (block.timestamp > exclusivityDeadline) return;
            revert ExclusiveSignatureRequired(); /* signature is required inside exclusivity window */
        }

        (uint40 fillDeadline, uint64 nonce, uint256 quotedAmount, uint256 takerAmount,
            bytes calldata authoritySig) = parseTakerArgs(ctx.chopTakerArgs(141));

        if (block.timestamp > fillDeadline) {
            if (block.timestamp > exclusivityDeadline) return;
            revert ExclusiveSignatureExpired(); /* signature expired, but exclusivity window has not ended */
        }

        if (ctx.query.isExactIn) ctx.swap.amountOut = takerAmount;
        else ctx.swap.amountIn = takerAmount;

        uint256 quotedAmountIn = ctx.swap.amountIn;
        uint256 quotedAmountOut = ctx.swap.amountOut;
        if (sell) {
            quotedAmountIn = quotedAmount;
            require(ctx.swap.amountIn >= quotedAmountIn, ExclusiveAmountInWorseThanQuoted());
        } else {
            quotedAmountOut = quotedAmount;
            require(ctx.swap.amountOut <= quotedAmountOut, ExclusiveAmountOutWorseThanQuoted());
        }

        bytes32 structHash = ctx.hashTypedData(keccak256(abi.encode(
            EXCLUSIVE_TYPEHASH, ctx.query.orderHash, ctx.query.taker, fillDeadline, nonce, quotedAmountIn, quotedAmountOut
        )));
        require(authority.recoverOrIsValidSignature(structHash, authoritySig), ExclusiveInvalidAuthoritySignature());

        ctx.setNextPC(nextPC);
        if (nonce == FULL_FILL_RESERVED_NONCE) {
            if (sell ? ctx.swap.amountOut == ctx.swap.balanceOut : ctx.swap.amountIn == ctx.swap.balanceIn) return;
            revert ExclusivePartialFillWithZeroNonce();
        }

        ctx.runLoop();

        Storage storage $ = store();
        (uint256 slot, uint256 bit) = bitmapPosition(nonce);
        uint256 bitmap = $.bitmap[authority][slot];
        require(bitmap & bit == 0, ExclusiveFillReplayDetected());
        if (!ctx.vm.isStaticContext) $.bitmap[authority][slot] = bitmap | bit;
    }
}
