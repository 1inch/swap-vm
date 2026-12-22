// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { ReentrancyProtection } from "../../libs/ReentrancyProtection.sol";
import { StorageSlots } from "../../libs/StorageSlots.sol";
import { MemoryPtr, MemoryPtrLib } from "../../libs/utils/MemoryPtr.sol";
import { OpcodeHeader } from "../../libs/vm/OpcodeHeader.sol";
import { Opcode } from "../../libs/vm/OpcodeList.sol";
import { Context } from "../../libs/vm/VM.sol";

/// @notice InvalidateTokenIn opcode, bounds cumulative amount in across all fills by the strategy balance in
///   Reduces balance registries according to the filled portion
///   Balance in is cached at the moment of opcode execution while amount in is taken after rest of strategy executed
/// @dev Encoding: []
/// @dev The opcode supposes exact buy intention, fees should be taken in token out
/// @dev The opcode is expected to be executed only once in strategy flow, storage vars are written by the first-met opcode instance
library InvalidateTokenIn {
    using OpcodeHeader for MemoryPtr;

    error InvalidateTokenInExceeded(uint256 filled, uint256 amount, uint256 balance);

    Opcode constant opcode = Opcode.InvalidateTokenIn;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf();
    }

    function build() internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf())).resolve();
    }

    function build(MemoryPtr ptrStart) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptrStart.patchLength(ptr);
    }

    struct Storage {
        mapping(address maker => mapping(bytes32 orderHash => mapping(address token => uint256))) filled;
    }

    function store() internal pure returns (Storage storage $) {
        bytes32 slot = StorageSlots.InvalidateTokenIn;
        assembly ("memory-safe") { $.slot := slot }
    }

    function exec(Context memory ctx, bytes calldata) internal {
        Storage storage $ = store();

        uint256 balanceIn = ctx.swap.balanceIn;
        uint256 filled = $.filled[ctx.query.maker][ctx.query.orderHash][ctx.query.tokenIn];

        ctx.swap.balanceIn = balanceIn - filled;
        ctx.swap.balanceOut = ctx.swap.balanceOut * ctx.swap.balanceIn / balanceIn; // Maker spending round down
        ctx.swap.surcharge = ctx.swap.surcharge * ctx.swap.balanceIn / balanceIn; // Max discount round down

        (uint256 amountIn,) = ctx.runLoop();

        filled += amountIn;
        require(filled <= balanceIn, InvalidateTokenInExceeded(filled, amountIn, balanceIn));

        if (!ctx.vm.isStaticContext) {
            $.filled[ctx.query.maker][ctx.query.orderHash][ctx.query.tokenIn] = filled;
        }
    }
}

contract InvalidateTokenInExternal {
    error InvalidateTokenInLocked();

    event InvalidateTokenInFilled(address indexed maker, bytes32 indexed orderHash);

    function tokenInInvalidators(address maker, bytes32 orderHash, address token) external view returns (uint256) {
        InvalidateTokenIn.Storage storage $ = InvalidateTokenIn.store();
        return $.filled[maker][orderHash][token];
    }

    function invalidateTokenIn(bytes32 orderHash, address token) external {
        require(!ReentrancyProtection.isLocked(orderHash), InvalidateTokenInLocked());

        InvalidateTokenIn.Storage storage $ = InvalidateTokenIn.store();
        $.filled[msg.sender][orderHash][token] = type(uint256).max;

        emit InvalidateTokenInFilled(msg.sender, orderHash);
    }
}

/// @notice InvalidateTokenOut opcode, bounds cumulative amount out across all fills by the strategy balance out
///   Reduces balance registries according to the filled portion
///   Balance out is cached at the moment of opcode execution while amount out is taken after rest of strategy executed
/// @dev Encoding: []
/// @dev The opcode supposes exact sell intention, fees should be taken in token in
/// @dev The opcode is expected to be executed only once in strategy flow, storage vars are written by the first-met opcode instance
library InvalidateTokenOut {
    using OpcodeHeader for MemoryPtr;

    using Math for uint256;

    error InvalidateTokenOutExceeded(uint256 filled, uint256 amount, uint256 balance);

    Opcode constant opcode = Opcode.InvalidateTokenOut;

    function sizeOf() internal pure returns (uint256) {
        return OpcodeHeader.sizeOf();
    }

    function build() internal pure returns (bytes memory) {
        return build(MemoryPtrLib.alloc(sizeOf())).resolve();
    }

    function build(MemoryPtr ptrStart) internal pure returns (MemoryPtr ptr) {
        ptr = ptrStart.pushHeader(opcode);
        ptrStart.patchLength(ptr);
    }

    struct Storage {
        mapping(address maker => mapping(bytes32 orderHash => mapping(address token => uint256))) filled;
    }

    function store() internal pure returns (Storage storage $) {
        bytes32 slot = StorageSlots.InvalidateTokenOut;
        assembly ("memory-safe") { $.slot := slot }
    }

    function exec(Context memory ctx, bytes calldata) internal {
        Storage storage $ = store();

        uint256 balanceOut = ctx.swap.balanceOut;
        uint256 filled = $.filled[ctx.query.maker][ctx.query.orderHash][ctx.query.tokenOut];

        ctx.swap.balanceOut = balanceOut - filled;
        ctx.swap.balanceIn = (ctx.swap.balanceIn * ctx.swap.balanceOut).ceilDiv(balanceOut); // Maker income round up
        ctx.swap.surcharge = ctx.swap.surcharge * ctx.swap.balanceOut / balanceOut; // Max discount round down

        (, uint256 amountOut) = ctx.runLoop();

        filled += amountOut;
        require(filled <= balanceOut, InvalidateTokenOutExceeded(filled, amountOut, balanceOut));

        if (!ctx.vm.isStaticContext) {
            $.filled[ctx.query.maker][ctx.query.orderHash][ctx.query.tokenOut] = filled;
        }
    }
}

contract InvalidateTokenOutExternal {
    error InvalidateTokenOutLocked();

    event InvalidateTokenOutFilled(address indexed maker, bytes32 indexed orderHash);

    function tokenOutInvalidators(address maker, bytes32 orderHash, address token) external view returns (uint256) {
        InvalidateTokenOut.Storage storage $ = InvalidateTokenOut.store();
        return $.filled[maker][orderHash][token];
    }

    function invalidateTokenOut(bytes32 orderHash, address token) external {
        require(!ReentrancyProtection.isLocked(orderHash), InvalidateTokenOutLocked());

        InvalidateTokenOut.Storage storage $ = InvalidateTokenOut.store();
        $.filled[msg.sender][orderHash][token] = type(uint256).max;

        emit InvalidateTokenOutFilled(msg.sender, orderHash);
    }
}
