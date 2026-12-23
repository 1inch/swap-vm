// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";

import { StorageSlots } from "../../libs/StorageSlots.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice InvalidateBit opcode, restricts order to be executed only once by maker-scoped nonce
/// @dev Encoding: [uint32 bitIndex]
library InvalidateBit {
    using CalldataParse for bytes;
    using OpcodeHeader for MemoryPtr;

    error InvalidateBitAlreadySet(address maker, uint256 bitIndex, uint256 bitmap);

    Opcode constant opcode = Opcode.InvalidateBit;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 4;
    }

    function build(uint32 bitIndex) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), bitIndex).resolve();
    }

    function build(MemoryPtr ptrStart, uint32 bitIndex) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(bitIndex, 4);
        ptrStart.patchLength(ptr);
    }

    function parse(bytes calldata args) internal pure returns (uint32 bitIndex) {
        bitIndex = args.at(0).asU32();
    }

    struct Storage {
        mapping(address maker => mapping(uint256 slotIndex => uint256)) bitmap;
    }

    function store() internal pure returns (Storage storage $) {
        bytes32 slot = StorageSlots.InvalidateBit;
        assembly ("memory-safe") { $.slot := slot }
    }

    function exec(Context memory ctx, bytes calldata args) internal {
        Storage storage $ = store();
        uint32 bitIndex = parse(args);
        uint256 slot = bitIndex >> 8;
        uint256 bit = 1 << (bitIndex & 0xff);

        ctx.runLoop();

        uint256 bitmap = $.bitmap[ctx.query.maker][slot];
        require(bitmap & bit == 0, InvalidateBitAlreadySet(ctx.query.maker, bitIndex, bitmap));
        if (!ctx.vm.isStaticContext) $.bitmap[ctx.query.maker][slot] = bitmap | bit;
    }
}

contract InvalidateBitExternal {
    event InvalidateBitUpdated(address indexed maker, uint256 slotIndex, uint256 slotValue);

    function bitInvalidators(address maker, uint256 slotIndex) external view returns (uint256) {
        InvalidateBit.Storage storage $ = InvalidateBit.store();
        return $.bitmap[maker][slotIndex];
    }

    function invalidateBit(uint256 bitIndex) external {
        InvalidateBit.Storage storage $ = InvalidateBit.store();

        uint256 slot = bitIndex >> 8;
        uint256 newSlotValue = $.bitmap[msg.sender][slot] | (1 << (bitIndex & 0xff));
        $.bitmap[msg.sender][slot] = newSlotValue;
        emit InvalidateBitUpdated(msg.sender, slot, newSlotValue);
    }

    function invalidateBits(uint256 slot, uint256 mask) external {
        InvalidateBit.Storage storage $ = InvalidateBit.store();

        uint256 newSlotValue = $.bitmap[msg.sender][slot] | mask;
        $.bitmap[msg.sender][slot] = newSlotValue;
        emit InvalidateBitUpdated(msg.sender, slot, newSlotValue);
    }
}
