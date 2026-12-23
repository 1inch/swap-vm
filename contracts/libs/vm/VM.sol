// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import { CalldataCut } from "@1inch/solidity-utils/contracts/libraries/CalldataCut.sol";
import { CalldataPtr, CalldataPtrLib } from "@1inch/solidity-utils/contracts/libraries/CalldataPtr.sol";

import { FeeMeta, FeeReceiver } from "../ProtocolFee.sol";

/// @dev Represents the state of the VM
/// @param isStaticContext Whether the quote is in a static context (e.g., for quoting)
/// @param nextPC The program counter for the next instruction to execute
/// @param programPtr Pointer to the program in calldata (offset and length)
/// @param takerArgsPtr Pointer to the taker's data in calldata (offset and length)
/// @param dispatch Opcode dispatcher: maps an opcode index to its instruction handler and executes it
/// @dev This struct is used to track the execution state of instructions during a swap
struct VM {
    bool isStaticContext;
    uint256 nextPC;
    CalldataPtr programPtr; // Use ContextLib.program()
    CalldataPtr takerArgsPtr; // Use ContextLib.takerArgs()
    bytes32 eip712DomainSeparator; // Use ContextLib.hashTypedData()
    function(Context memory, uint256, bytes calldata) internal dispatch;
}

/// @dev Represents the read-only swap information
/// @param orderHash The unique (per maker) position/strategy identifier for the swap position
/// @param maker The address of the maker (the one who provides liquidity)
/// @param taker The address of the taker (the one who performs the swap)
/// @param tokenIn The address of the input token
/// @param tokenOut The address of the output token
/// @param isExactIn Flag if taker-specified amount is of input or output token
struct SwapQuery {
    bytes32 orderHash;
    address maker;
    address taker;
    address tokenIn;
    address tokenOut;
    bool isExactIn;
}

/// @dev Registers used to compute missing amount: `isExactIn() ? amountOut : amountIn`
/// @param balanceIn The current balance of the input token
/// @param balanceOut The current balance of the output token
/// @param amountIn The amount of input token being swapped
/// @param amountOut The amount of output token being swapped
/// @param surcharge Intermediary balance in / out modification accumulator
struct SwapRegisters {
    uint256 balanceIn;
    uint256 balanceOut;
    uint256 amountIn;
    uint256 amountOut;
    uint256 surcharge;
}

/// @dev Pending protocol fees to claim during transfers phase
/// @param meta Packed meta information
/// @param receivers Packed receivers array
/// @param surplusEstimation Estimated maker spend or receive for surplus calculaiton
struct ProtocolFee {
    FeeMeta meta;
    FeeReceiver[] receivers;
    uint256 surplusEstimation;
}

/// @title SwapVM context
/// @notice Complete execution state for a swap operation
/// @param vm The VM execution state including program counter and bytecode
/// @param query Read-only swap information (maker, taker, tokens, etc.)
/// @param swap Mutable registers for computing swap amounts
struct Context {
    VM vm;
    SwapQuery query;
    SwapRegisters swap;
    ProtocolFee fee;
}
using ContextLib for Context global;

/// @title ContextLib
/// @notice Library for managing VM execution context and program execution
library ContextLib {
    using CalldataCut for bytes;

    /// @dev Program counter overflows program length
    error RunLoopExceedProgramLength(uint256 pc, uint256 programLength);

    /// @dev Taker arguments shorter than requested length
    error InsufficientTakerArgs(uint256 expected, uint256 actual);

    /// @notice Get the program bytecode from context
    /// @param ctx Execution context
    /// @return Program bytecode as calldata slice
    function program(Context memory ctx) internal pure returns (bytes calldata) {
        return ctx.vm.programPtr.toBytes();
    }

    /// @notice Get remaining taker arguments from context
    /// @param ctx Execution context
    /// @return Taker arguments as calldata slice
    function takerArgs(Context memory ctx) internal pure returns (bytes calldata) {
        return ctx.vm.takerArgsPtr.toBytes();
    }

    /// @notice Set the program counter to a specific position
    /// @param ctx Execution context
    /// @param pc New program counter value
    function setNextPC(Context memory ctx, uint256 pc) internal pure {
        ctx.vm.nextPC = pc;
    }

    /// @notice Consume and return taker arguments from the front
    /// @param ctx Execution context
    /// @param length Number of bytes to consume
    /// @return Consumed taker arguments (up to length bytes)
    function tryChopTakerArgs(Context memory ctx, uint256 length) internal pure returns (bytes calldata) {
        bytes calldata data = ctx.vm.takerArgsPtr.toBytes();
        length = Math.min(length, data.length);
        ctx.vm.takerArgsPtr = CalldataPtrLib.from(data.slice(length));
        return data.trim(length);
    }

    /// @notice Consume and return exactly `length` bytes of taker arguments from the front
    /// @param ctx Execution context
    /// @param length Exact number of bytes to consume
    /// @return Consumed taker arguments
    function chopTakerArgs(Context memory ctx, uint256 length) internal pure returns (bytes calldata) {
        bytes calldata data = ctx.vm.takerArgsPtr.toBytes();
        require(data.length >= length, InsufficientTakerArgs(length, data.length));
        ctx.vm.takerArgsPtr = CalldataPtrLib.from(data.slice(length));
        return data.trim(length);
    }

    function hashTypedData(Context memory ctx, bytes32 structHash) internal pure returns(bytes32) {
        return MessageHashUtils.toTypedDataHash(ctx.vm.eip712DomainSeparator, structHash);
    }

    /// @notice Execute program instructions sequentially
    /// @dev Iterates through bytecode, executing each instruction until program end
    /// @param ctx Execution context containing program and registers
    /// @return swapAmountIn Final computed input amount
    /// @return swapAmountOut Final computed output amount
    function runLoop(Context memory ctx) internal returns (uint256 swapAmountIn, uint256 swapAmountOut) {
        bytes calldata programBytes = ctx.program();

        uint256 length = programBytes.length;
        uint256 pcs = ctx.vm.nextPC;
        while (pcs < length) {
            uint256 opcode;
            bytes calldata args;

            assembly ("memory-safe") {
                let word := calldataload(add(programBytes.offset, pcs))

                opcode := shr(248, word)
                let argsLength := and(shr(240, word), 0xff)

                pcs := add(pcs, 2)

                args.offset := add(programBytes.offset, pcs)
                args.length := argsLength

                pcs := add(pcs, argsLength)
            }

            // Program counter should not exceed program length
            // In case this happened, parsed args read out-of-bounds
            if (pcs > length) revert RunLoopExceedProgramLength(pcs, length);

            ctx.vm.nextPC = pcs;
            ctx.vm.dispatch(ctx, opcode, args);
            pcs = ctx.vm.nextPC;
        }

        return (ctx.swap.amountIn, ctx.swap.amountOut);
    }
}
