// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { IAqua } from "@1inch/aqua/contracts/interfaces/IAqua.sol";

import { IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";
import { Context } from "../libs/VM.sol";
import { Opcode } from "../libs/OpcodeList.sol";
import { AquaSettle } from "../instructions/AquaSettle.sol";

import { Deadline, Salt } from "../instructions/Controls.sol";
import { Jump, JumpIfDirection } from "../instructions/Jumps.sol";
import { OnlyTakerTokenBalanceNonZero, OnlyTakerTokenBalanceGte, OnlyTakerTokenSupplyShareGte, OnlyTxOriginTokenBalanceNonZero } from "../instructions/TokenValidators.sol";
import { XYCSwap } from "../instructions/XYCSwap.sol";
import { DynamicBalances, DynamicBalancesExternal } from "../instructions/Balances.sol";
import { RequireMinRate } from "../instructions/MinRate.sol";
import { XYCConcentrateSwap } from "../instructions/XYCConcentrate.sol";
import { Decay, DecayExternal } from "../instructions/Decay.sol";
import { FeeFlatIn } from "../instructions/FeeFlat.sol";
import { FeeProtocol } from "../instructions/FeeProtocol.sol";
import { Extruction } from "../instructions/Extruction.sol";
import { PeggedSwap } from "../instructions/PeggedSwap.sol";

abstract contract AquaOpcodes is DynamicBalancesExternal, DecayExternal {
    error UnknownOpcode(uint256 opcode);
    error UnknownSettlement(uint256 opcode);

    /// @notice Aqua, where Aqua makers keep their strategies' balances
    IAqua public immutable AQUA;
    /// @notice WETH, AquaSettle pays and unwraps native coin through it
    IWETH public immutable WETH;

    /// @param aqua Address of Aqua, AquaSettle settles through it
    /// @param weth Address of WETH, AquaSettle pays and unwraps native coin through it
    constructor(address aqua, address weth) {
        AQUA = IAqua(aqua);
        WETH = IWETH(weth);
    }

    /// @notice Settlement dispatcher, for the settlement the program starts with
    function _runSettlement(Context memory ctx) internal {
        (uint256 opcode, bytes calldata args) = ctx.settlement();
        if (opcode == AquaSettle.opcode.asU8()) AquaSettle.exec(ctx, args, AQUA, address(WETH));
        else revert UnknownSettlement(opcode);
    }

    /// @notice Opcode direct dispatcher
    function _runOpcode(Context memory ctx, uint256 opcode, bytes calldata args) internal virtual {
             if (opcode == Salt.opcode.asU8()) Salt.exec(ctx, args);
        else if (opcode == Deadline.opcode.asU8()) Deadline.exec(ctx, args);
        else if (opcode == OnlyTxOriginTokenBalanceNonZero.opcode.asU8()) OnlyTxOriginTokenBalanceNonZero.exec(ctx, args);
        else if (opcode == OnlyTakerTokenBalanceNonZero.opcode.asU8()) OnlyTakerTokenBalanceNonZero.exec(ctx, args);
        else if (opcode == OnlyTakerTokenBalanceGte.opcode.asU8()) OnlyTakerTokenBalanceGte.exec(ctx, args);
        else if (opcode == OnlyTakerTokenSupplyShareGte.opcode.asU8()) OnlyTakerTokenSupplyShareGte.exec(ctx, args);
        else if (opcode == Jump.opcode.asU8()) Jump.exec(ctx, args);
        else if (opcode == JumpIfDirection.opcode.asU8()) JumpIfDirection.exec(ctx, args);
        else if (opcode == DynamicBalances.opcode.asU8()) DynamicBalances.exec(ctx, args);
        else if (opcode == XYCConcentrateSwap.opcode.asU8()) XYCConcentrateSwap.exec(ctx, args);
        else if (opcode == PeggedSwap.opcode.asU8()) PeggedSwap.exec(ctx, args);
        else if (opcode == XYCSwap.opcode.asU8()) XYCSwap.exec(ctx, args);
        else if (opcode == FeeFlatIn.opcode.asU8()) FeeFlatIn.exec(ctx, args);
        else if (opcode == FeeProtocol.opcode.asU8()) FeeProtocol.exec(ctx, args);
        else if (opcode == Decay.opcode.asU8()) Decay.exec(ctx, args);
        else if (opcode == RequireMinRate.opcode.asU8()) RequireMinRate.exec(ctx, args);
        else if (opcode == Extruction.opcode.asU8()) Extruction.exec(ctx, args);
        else revert UnknownOpcode(opcode);
    }
}
