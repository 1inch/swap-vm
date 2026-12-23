// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";

import { Encode } from "../../libs/utils/Encode.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice Whitelist opcode, jumps to the specified program counter if the taker is whitelisted,
///   continues execution normally otherwise
/// @dev Encoding: [uint16 nextPC, uint80 allowedTakers[N]]
///   `nextPC` is expected to be a valid, instruction-aligned offset in `program`
/// @dev Address packing trade-off: only the last 10 bytes of each address are compared
///   Mining 80 bits of an address takes millions of GPU-years, still avoid "free money" orders for long-known accounts
///   Birthday attack 80-bit collisions are feasible, however both accounts are controlled by a single attacker, not a bypass
library Whitelist {
    using CalldataParse for bytes;
    using OpcodeHeader for MemoryPtr;

    error WhitelistCoequalEmptyList();

    Opcode constant opcode = Opcode.Whitelist;

    function sizeOf(uint256 allowedTakersLen) internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 2 + allowedTakersLen * 10;
    }

    function build(uint16 nextPC, address[] memory allowedTakers) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf(allowedTakers.length)), nextPC, allowedTakers).resolve();
    }

    function build(MemoryPtr ptrStart, uint16 nextPC, address[] memory allowedTakers) internal pure returns (MemoryPtr ptr) {
        require(allowedTakers.length > 0, WhitelistCoequalEmptyList());

        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(nextPC, 2);
        for (uint256 i; i < allowedTakers.length; i++) {
            ptr = ptr.push(Encode.halfAddress(allowedTakers[i]), 10);
        }
        ptrStart.patchLength(ptr);
    }

    function patchNextPC(MemoryPtr ptrStart, uint16 nextPC) internal pure {
        ptrStart.skip(OpcodeHeader.sizeOf()).patch(nextPC, 2);
    }

    function parseNextPC(bytes calldata args) internal pure returns (uint16 nextPC) {
        nextPC = args.at(0).asU16();
    }

    function parseTaker(bytes calldata args, uint256 i) internal pure returns (uint80 allowedTaker) {
        unchecked { allowedTaker = args.at(2 + i * 10).asU80(); }
    }

    function parseTakersCount(bytes calldata args) internal pure returns (uint256 count) {
        unchecked { count = (args.length - 2) / 10; }
    }

    function exec(Context memory ctx, bytes calldata args) internal pure {
        uint80 sender = Encode.halfAddress(ctx.query.taker);

        uint256 count = parseTakersCount(args);
        for (uint256 i; i < count; i++) {
            if (sender == parseTaker(args, i)) {
                ctx.setNextPC(parseNextPC(args));
                return;
            }
        }
    }
}
