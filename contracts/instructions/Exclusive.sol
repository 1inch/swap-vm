// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";
import { ECDSA } from "@1inch/solidity-utils/contracts/libraries/ECDSA.sol";

import { Context } from "../libs/VM.sol";
import { Opcode } from "../libs/OpcodeList.sol";
import { MemoryPtr, MemoryPtrLib } from "../libs/MemoryPtr.sol";
import { StorageSlots } from "../libs/StorageSlots.sol";
import { InstructionBuilder } from "../libs/InstructionBuilder.sol";

/// @notice Exclusive taker order execution with authority-signed amountIn and amountOut bounds
/// @dev Encoding: [uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority]
/// @dev Taker args:
///   - `0x00` (1 byte): no exclusive payload (only allowed when `block.timestamp > exclusivityDeadline`)
///   - `0x01` + 173 bytes: [uint40 fillDeadline, uint64 nonce, uint256 quotedAmountIn, uint256 quotedAmountOut, uint256 takerAmount, bytes64 signature]
///     Active while `block.timestamp <= fillDeadline` (even past `exclusivityDeadline`).
///     If `block.timestamp > fillDeadline` and `block.timestamp > exclusivityDeadline`, the 173-byte payload is consumed and ignored, falling back to subsequent instructions.
///   For sell orders (`sell == true`), `balanceOut = quotedAmountOut` and `balanceIn = takerAmount >= quotedAmountIn`.
///   For buy orders (`sell == false`), `balanceIn = quotedAmountIn` and `balanceOut = takerAmount <= quotedAmountOut`.
///   Any `nonce != FULL_FILL_RESERVED_NONCE` is invalidated in the authority's bitmap to prevent replay attacks.
library Exclusive {
    using InstructionBuilder for MemoryPtr;
    using CalldataCut for bytes;
    using CalldataParse for bytes;
    using ECDSA for address;

    error ExclusiveInvalidTakerArgs();
    error ExclusiveSignatureRequired();
    error ExclusiveSignatureExpired();
    error ExclusiveAmountInWorseThanQuoted();
    error ExclusiveAmountOutWorseThanQuoted();
    error ExclusiveInvalidAuthoritySignature();
    error ExclusiveFillReplayDetected();

    Opcode constant opcode = Opcode.Exclusive;

    /// @dev Skips replay protection for exclusive execution (reserved for 100% fills)
    uint64 constant FULL_FILL_RESERVED_NONCE = 0;

    /// @notice EIP-712 typehash for Exclusive struct
    bytes32 public constant EXCLUSIVE_TYPEHASH = keccak256(
        "Exclusive("
            "bytes32 orderHash,"
            "address taker,"
            "uint40 fillDeadline,"
            "uint64 nonce,"
            "uint256 amountIn,"
            "uint256 amountOut"
        ")"
    );

    function sizeOf() internal pure returns (uint256) {
        return InstructionBuilder.sizeOf() + 28;
    }

    function build(uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), nextPC, sell, exclusivityDeadline, authority).resolve();
    }

    function build(
        MemoryPtr ptrStart, uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority
    ) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(nextPC, 2).push(InstructionBuilder.encodeBool(sell, 0)).push(exclusivityDeadline, 5).push(authority);
        ptrStart.patchLength(ptr);
    }

    function patchNextPC(MemoryPtr ptrStart, uint16 nextPC) internal pure {
        ptrStart.skip(InstructionBuilder.sizeOf()).patch(nextPC, 2);
    }

    function parse(bytes calldata args) internal pure returns (uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority) {
        nextPC = args.at(0).asU16();
        sell = args.at(2).asBool(0);
        exclusivityDeadline = args.at(3).asU40();
        authority = args.at(8).asAddress();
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
        (uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority) = parse(args);

        bytes calldata exclusivityPrefix = ctx.tryChopTakerArgs(1);
        uint8 hasExclusivityData = exclusivityPrefix.at(0).asU8();
        require((exclusivityPrefix.length == 1) && (hasExclusivityData <= 1), ExclusiveInvalidTakerArgs());

        if (hasExclusivityData == 0) {
            if (block.timestamp > exclusivityDeadline) return;
            revert ExclusiveSignatureRequired(); /* signature is required inside exclusivity window */
        }

        bytes calldata choppedData = ctx.tryChopTakerArgs(173);
        require(choppedData.length == 173, ExclusiveInvalidTakerArgs());

        uint40 fillDeadline = choppedData.at(0).asU40();
        if (block.timestamp > fillDeadline) {
            if (block.timestamp > exclusivityDeadline) return;
            revert ExclusiveSignatureExpired(); /* signature expired, but exclusivity window has not ended */
        }

        uint64 nonce = choppedData.at(5).asU64();
        uint256 quotedAmountIn = choppedData.at(13).asU256();
        uint256 quotedAmountOut = choppedData.at(45).asU256();
        uint256 takerAmount = choppedData.at(77).asU256();
        bytes calldata authoritySig = choppedData.slice(109);

        bytes32 structHash = ctx.hashTypedData(keccak256(abi.encode(
            EXCLUSIVE_TYPEHASH, ctx.query.orderHash, ctx.query.taker, fillDeadline, nonce, quotedAmountIn, quotedAmountOut
        )));
        require(authority.recoverOrIsValidSignature(structHash, authoritySig), ExclusiveInvalidAuthoritySignature());

        if (sell) {
            require(takerAmount >= quotedAmountIn, ExclusiveAmountInWorseThanQuoted());
            ctx.swap.balanceIn = takerAmount;
            ctx.swap.balanceOut = quotedAmountOut;
        } else {
            require(takerAmount <= quotedAmountOut, ExclusiveAmountOutWorseThanQuoted());
            ctx.swap.balanceIn = quotedAmountIn;
            ctx.swap.balanceOut = takerAmount;
        }

        ctx.setNextPC(nextPC);
        ctx.runLoop();

        if (nonce != FULL_FILL_RESERVED_NONCE) {
            Storage storage $ = store();
            (uint256 slot, uint256 bit) = bitmapPosition(nonce);
            uint256 bitmap = $.bitmap[authority][slot];
            require(bitmap & bit == 0, ExclusiveFillReplayDetected());
            if (!ctx.vm.isStaticContext) $.bitmap[authority][slot] = bitmap | bit;
        }
    }
}

