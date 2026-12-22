// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";

import { Encode } from "../../libs/utils/Encode.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice FeeProtocolSurplus opcode, set maker total receive or spend estimation in addition to FeeProtocol which set receivers
/// @dev Encoding: [bool isTokenIn, uint128 estimated]
///   isTokenIn should match the flag set in FeeProtocol
/// @dev Supports only single direction swaps, scales estimation according to the amount-to-balance proportion
/// @dev The opcode is expected to be executed only once in strategy flow, fee registers are written by the first-met opcode instance
///   The opcode is expected to be applied before InvalidateTokenIn or InvalidateTokenOut to apply scaling properly
library FeeProtocolSurplus {
    using CalldataParse for bytes;
    using OpcodeHeader for MemoryPtr;

    using Math for uint256;

    Opcode constant opcode = Opcode.FeeProtocolSurplus;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf() + 1 + 16;
    }

    function build(bool isTokenIn, uint128 estimated) internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf()), isTokenIn, estimated).resolve();
    }

    function build(MemoryPtr ptrStart, bool isTokenIn, uint128 estimated) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptr = ptr.push(Encode.bit(isTokenIn, 0)).push(estimated, 16);
        ptrStart.patchLength(ptr);
    }

    function parse(bytes calldata args) internal pure returns (bool isTokenIn, uint128 estimated) {
        isTokenIn = args.at(0).asBool(0);
        estimated = args.at(1).asU128();
    }

    function exec(Context memory ctx, bytes calldata args) internal {
        (bool isTokenIn, uint128 estimated) = parse(args);

        if (isTokenIn) {
            uint256 balanceOut = ctx.swap.balanceOut;
            ctx.runLoop();

            // Estimated receive round up to shrink surplus fee
            ctx.fee.surplusEstimation = (estimated * ctx.swap.amountOut).ceilDiv(balanceOut);
        } else {
            uint256 balanceIn = ctx.swap.balanceIn;
            ctx.runLoop();

            // Estimated spend round down to shrink surplus fee
            ctx.fee.surplusEstimation = estimated * ctx.swap.amountIn / balanceIn;
        }
    }
}
