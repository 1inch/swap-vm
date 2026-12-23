// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { CalldataParse } from "@1inch/solidity-utils/contracts/libraries/CalldataParse.sol";

import { ISwapVM } from "../../interfaces/ISwapVM.sol";
import { Opcode } from "../vm/OpcodeList.sol";

/// @dev Reserved, zero: everything the traits carried is in the program now
type MakerTraits is uint256;

/// @notice Layout of `Order.data` and builder of orders from the former maker traits arguments
/// @dev `Order.data` is [address tokenA][address tokenB][program], tokenA below tokenB; the program starts with its
///   settlement, which tells the order type. The order no longer carries traits: the receiver, unwrap, Permit2, zero
///   amountIn and the maker hooks are SimpleSettle and AquaSettle arguments. Arguments that only the traits carried
///   revert, `useAquaInsteadOfSignature` is ignored
library MakerTraitsLib {
    using CalldataParse for bytes;

    uint256 internal constant PROGRAM_OFFSET = 40;

    error MakerTraitsUnsupportedArgs();
    error MakerTraitsTokensNotSorted();
    error MakerTraitsMissingProgram();

    /// @notice Arguments for building maker order
    /// @param maker Liquidity provider address
    /// @param receiver Must be zero, SimpleSettle carries it
    /// @param tokenA Token with lower address
    /// @param tokenB Token with greater address
    /// @param shouldUnwrapWeth Must be false, SimpleSettle carries it
    /// @param useAquaInsteadOfSignature Ignored, an Aqua order starts with AquaSettle
    /// @param allowZeroAmountIn Must be false, the settlement carries it
    /// @param usePermit2 Must be false, SimpleSettle carries it
    /// @param hasPreTransferInHook Must be false, the settlement carries the hooks
    /// @param hasPostTransferInHook Must be false
    /// @param hasPreTransferOutHook Must be false
    /// @param hasPostTransferOutHook Must be false
    /// @param preTransferInTarget Must be zero
    /// @param preTransferInData Must be empty
    /// @param postTransferInTarget Must be zero
    /// @param postTransferInData Must be empty
    /// @param preTransferOutTarget Must be zero
    /// @param preTransferOutData Must be empty
    /// @param postTransferOutTarget Must be zero
    /// @param postTransferOutData Must be empty
    /// @param program VM bytecode to execute, starting with its settlement
    struct Args {
        address maker;
        address receiver;

        address tokenA;
        address tokenB;

        bool shouldUnwrapWeth;
        bool useAquaInsteadOfSignature;
        bool allowZeroAmountIn;
        bool usePermit2;
        bool hasPreTransferInHook;
        bool hasPostTransferInHook;
        bool hasPreTransferOutHook;
        bool hasPostTransferOutHook;

        address preTransferInTarget;
        bytes preTransferInData;
        address postTransferInTarget;
        bytes postTransferInData;
        address preTransferOutTarget;
        bytes preTransferOutData;
        address postTransferOutTarget;
        bytes postTransferOutData;
        bytes program;
    }

    /// @notice Build maker order from arguments
    /// @dev Packs tokens and program into Order structure
    /// @param args Order configuration arguments
    /// @return order Complete Order ready for execution or signing
    function build(Args memory args) internal pure returns (ISwapVM.Order memory order) {
        require(args.tokenA < args.tokenB, MakerTraitsTokensNotSorted());
        require(
            args.receiver == address(0) &&
            !args.shouldUnwrapWeth &&
            !args.allowZeroAmountIn &&
            !args.usePermit2 &&
            !args.hasPreTransferInHook &&
            !args.hasPostTransferInHook &&
            !args.hasPreTransferOutHook &&
            !args.hasPostTransferOutHook &&
            args.preTransferInTarget == address(0) &&
            args.preTransferInData.length == 0 &&
            args.postTransferInTarget == address(0) &&
            args.postTransferInData.length == 0 &&
            args.preTransferOutTarget == address(0) &&
            args.preTransferOutData.length == 0 &&
            args.postTransferOutTarget == address(0) &&
            args.postTransferOutData.length == 0,
            MakerTraitsUnsupportedArgs()
        );

        return ISwapVM.Order({
            maker: args.maker,
            traits: MakerTraits.wrap(0),
            data: abi.encodePacked(args.tokenA, args.tokenB, args.program)
        });
    }

    /// @dev Missing bytes read as zeros, the program then fails to slice
    function tokens(bytes calldata data) internal pure returns (address tokenA, address tokenB) {
        tokenA = data.at(0).asAddress();
        tokenB = data.at(20).asAddress();
    }

    function program(bytes calldata data) internal pure returns (bytes calldata) {
        require(data.length >= PROGRAM_OFFSET, MakerTraitsMissingProgram());
        return data[PROGRAM_OFFSET:];
    }

    /// @notice Whether the order is an Aqua order: its program starts with AquaSettle
    function isAqua(ISwapVM.Order calldata order) internal pure returns (bool) {
        bytes calldata data = order.data;
        return data.length > PROGRAM_OFFSET && uint8(data[PROGRAM_OFFSET]) == Opcode.AquaSettle.asU8();
    }
}
