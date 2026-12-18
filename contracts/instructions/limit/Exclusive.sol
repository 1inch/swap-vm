// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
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
/// @dev Encoding: [uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority]
/// @dev Taker args: Optional<[uint40 fillDeadline, uint64 nonce, uint256 quotedAmountIn, uint256 quotedAmountOut, uint256 takerAmount, bytes64 signature]>
///   Leading byte is `0x00` for None (no payload) or `0x01` for Some (followed by 173 bytes).
///   For sell orders (`sell == true`), `balanceOut` is preserved and `balanceIn = ceil(balanceOut * takerAmount / quotedAmountOut)` with `takerAmount >= quotedAmountIn`.
///   For buy orders (`sell == false`), `balanceIn` is preserved and `balanceOut = floor(balanceIn * takerAmount / quotedAmountIn)` with `takerAmount <= quotedAmountOut`.
///   After execution, the taker-specified swap side must match the exact quoted/taker amount (`isExactIn ? amountIn == (sell ? takerAmount : quotedAmountIn) : amountOut == (sell ? quotedAmountOut : takerAmount)`).
///   Any `nonce != FULL_FILL_RESERVED_NONCE` is invalidated in the authority's bitmap to prevent replay attacks.
library Exclusive {
    using OpcodeHeader for MemoryPtr;
    using CalldataCut for bytes;
    using CalldataParse for bytes;
    using ECDSA for address;
    using Math for uint256;

    error ExclusiveInvalidTakerArgs();
    error ExclusiveSignatureRequired();
    error ExclusiveSignatureExpired();
    error ExclusiveAmountInWorseThanQuoted();
    error ExclusiveAmountOutWorseThanQuoted();
    error ExclusiveInvalidAuthoritySignature();
    error ExclusiveFillAmountMismatch();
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
        return OpcodeHeader.sizeOf() + 28;
    }

    function build(uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), nextPC, sell, exclusivityDeadline, authority).resolve();
    }

    function build(
        MemoryPtr ptrStart, uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority
    ) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(nextPC, 2).push(Encode.bit(sell, 0)).push(exclusivityDeadline, 5).push(authority);
        ptrStart.patchLength(ptr);
    }

    function patchNextPC(MemoryPtr ptrStart, uint16 nextPC) internal pure {
        ptrStart.skip(OpcodeHeader.sizeOf()).patch(nextPC, 2);
    }

    function parse(bytes calldata args) internal pure returns (uint16 nextPC, bool sell, uint40 exclusivityDeadline, address authority) {
        nextPC = args.at(0).asU16();
        sell = args.at(2).asBool(0);
        exclusivityDeadline = args.at(3).asU40();
        authority = args.at(8).asAddress();
    }

    function parseTakerArgs(bytes calldata args) internal pure returns (
        uint40 fillDeadline, uint64 nonce, uint256 quotedAmountIn, uint256 quotedAmountOut, 
        uint256 takerAmount, bytes calldata authoritySig
    ) {
        fillDeadline = args.at(0).asU40();
        nonce = args.at(5).asU64();
        quotedAmountIn = args.at(13).asU256();
        quotedAmountOut = args.at(45).asU256();
        takerAmount = args.at(77).asU256();
        authoritySig = args.slice(109);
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

        (uint40 fillDeadline, uint64 nonce, uint256 quotedAmountIn, uint256 quotedAmountOut,
            uint256 takerAmount, bytes calldata authoritySig) = parseTakerArgs(choppedData);

        if (block.timestamp > fillDeadline) {
            if (block.timestamp > exclusivityDeadline) return;
            revert ExclusiveSignatureExpired(); /* signature expired, but exclusivity window has not ended */
        }

        bytes32 structHash = ctx.hashTypedData(keccak256(abi.encode(
            EXCLUSIVE_TYPEHASH, ctx.query.orderHash, ctx.query.taker, fillDeadline, nonce, quotedAmountIn, quotedAmountOut
        )));
        require(authority.recoverOrIsValidSignature(structHash, authoritySig), ExclusiveInvalidAuthoritySignature());

        if (sell) {
            require(takerAmount >= quotedAmountIn, ExclusiveAmountInWorseThanQuoted());
            ctx.swap.balanceIn = ctx.swap.balanceOut.mulDiv(takerAmount, quotedAmountOut, Math.Rounding.Ceil);
        } else {
            require(takerAmount <= quotedAmountOut, ExclusiveAmountOutWorseThanQuoted());
            ctx.swap.balanceOut = ctx.swap.balanceIn.mulDiv(takerAmount, quotedAmountIn);
        }

        ctx.setNextPC(nextPC);
        (uint256 amountIn, uint256 amountOut) = ctx.runLoop();

        if (ctx.query.isExactIn) require(amountIn == (sell ? takerAmount : quotedAmountIn), ExclusiveFillAmountMismatch());
        else require(amountOut == (sell ? quotedAmountOut : takerAmount), ExclusiveFillAmountMismatch());

        if (nonce != FULL_FILL_RESERVED_NONCE) {
            Storage storage $ = store();
            (uint256 slot, uint256 bit) = bitmapPosition(nonce);
            uint256 bitmap = $.bitmap[authority][slot];
            require(bitmap & bit == 0, ExclusiveFillReplayDetected());
            if (!ctx.vm.isStaticContext) $.bitmap[authority][slot] = bitmap | bit;
        }
    }
}

