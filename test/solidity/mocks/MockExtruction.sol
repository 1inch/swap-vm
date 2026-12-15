// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { IExtruction } from "../../../contracts/instructions/interfaces/IExtruction.sol";

import { SwapQuery, SwapRegisters } from "../../../contracts/libs/vm/VM.sol";

/// @notice Mock Extruction implementation
contract MockExtruction is IExtruction {
    function extruction(
        bool,
        uint256 nextPC,
        SwapQuery calldata,
        SwapRegisters calldata swap,
        bytes calldata,
        bytes calldata
    ) external pure returns (uint256, uint256, SwapRegisters memory) {
        return (nextPC, 0, swap);
    }
}
