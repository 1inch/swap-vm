// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { ISwapVM } from "../../../contracts/interfaces/ISwapVM.sol";

import { SwapVMRouter } from "../helpers/SwapVMTestSetup.sol";

/**
 * @title ExactInOutSymmetry
 * @notice Tests exactIn(X) → Y, then exactOut(Y) should require X
 */
library ExactInOutSymmetry {
    error AsymmetryDetected(uint256 expectedIn, uint256 actualIn, uint256 diff);

    function assertSymmetry(
        SwapVMRouter swapVM,
        ISwapVM.Order memory order,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory takerDataExactIn,
        bytes memory takerDataExactOut,
        uint256 tolerance
    ) internal view {
        // ExactIn: amountIn → ?
        (, uint256 amountOut,) = swapVM.asView().quote(
            order, amountIn, takerDataExactIn
        );

        // ExactOut: ? → amountOut
        (uint256 amountInBack,,) = swapVM.asView().quote(
            order, amountOut, takerDataExactOut
        );

        uint256 diff = amountInBack > amountIn ?
            amountInBack - amountIn : amountIn - amountInBack;

        if (diff > tolerance) {
            revert AsymmetryDetected(amountIn, amountInBack, diff);
        }
    }

    function assertSymmetryBatch(
        SwapVMRouter swapVM,
        ISwapVM.Order memory order,
        address tokenIn,
        address tokenOut,
        uint256[] memory amounts,
        bytes memory takerDataExactIn,
        bytes memory takerDataExactOut,
        uint256 tolerance
    ) internal view {
        for (uint256 i = 0; i < amounts.length; i++) {
            assertSymmetry(
                swapVM, order, tokenIn, tokenOut, amounts[i],
                takerDataExactIn, takerDataExactOut, tolerance
            );
        }
    }
}
