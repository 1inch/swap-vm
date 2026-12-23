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

/// @notice PrivateOrder opcode, allows the order to be executed only by the specified taker
/// @dev Encoding: [uint80 allowedTaker]
/// @dev Address packing trade-off: only the last 10 bytes of each address are compared
///   Mining 80 bits of an address takes millions of GPU-years, still avoid "free money" orders for long-known accounts
///   Birthday attack 80-bit collisions are feasible, however both accounts are controlled by a single attacker, not a bypass
library PrivateOrder {
    using CalldataParse for bytes;
    using OpcodeHeader for MemoryPtr;

    error PrivateOrderInvalidTaker();

    Opcode constant opcode = Opcode.PrivateOrder;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 10;
    }

    function build(address allowedTaker) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), allowedTaker).resolve();
    }

    function build(MemoryPtr ptrStart, address allowedTaker) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(Encode.halfAddress(allowedTaker), 10);
        ptrStart.patchLength(ptr);
    }

    function parse(bytes calldata args) internal pure returns (uint80 allowedTaker) {
        allowedTaker = args.at(0).asU80();
    }

    function exec(Context memory ctx, bytes calldata args) internal pure {
        uint80 sender = Encode.halfAddress(ctx.query.taker);
        require(sender == parse(args), PrivateOrderInvalidTaker());
    }
}
