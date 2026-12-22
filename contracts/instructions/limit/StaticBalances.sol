// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";

import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice StaticBalances opcode, set context token balances to specified values
/// @dev Encoding: [uint256 balanceA, uint256 balanceB]
library StaticBalances {
    using CalldataParse for bytes;
    using OpcodeHeader for MemoryPtr;

    Opcode constant opcode = Opcode.StaticBalances;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 32 + 32;
    }

    function build(uint256 balanceA, uint256 balanceB) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), balanceA, balanceB).resolve();
    }

    function build(MemoryPtr ptrStart, uint256 balanceA, uint256 balanceB) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(balanceA, 32).push(balanceB, 32);
        ptrStart.patchLength(ptr);
    }

    function parse(bytes calldata args) internal pure returns (uint256 balanceA, uint256 balanceB) {
        balanceA = args.at(0).asU256();
        balanceB = args.at(32).asU256();
    }

    function exec(Context memory ctx, bytes calldata args) internal pure {
        uint256 balanceIn;
        uint256 balanceOut;
        if (ctx.query.tokenIn < ctx.query.tokenOut) (balanceIn, balanceOut) = parse(args);
        else (balanceOut, balanceIn) = parse(args);

        ctx.swap.balanceIn = balanceIn;
        ctx.swap.balanceOut = balanceOut;
    }
}
