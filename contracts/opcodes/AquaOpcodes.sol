// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { IAqua } from "@1inch/aqua/contracts/interfaces/IAqua.sol";

import { IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";

import { Decay, DecayExternal } from "../instructions/amm/Decay.sol";
import { DynamicBalances, DynamicBalancesExternal } from "../instructions/amm/DynamicBalances.sol";
import { PeggedSwap } from "../instructions/amm/PeggedSwap.sol";
import { XYCConcentrateSwap } from "../instructions/amm/XYCConcentrate.sol";
import { XYCSwap } from "../instructions/amm/XYCSwap.sol";
import { Deadline, Salt } from "../instructions/common/Controls.sol";
import { Jump, JumpIfDirection } from "../instructions/common/Jumps.sol";
import { RequireMinRate } from "../instructions/common/RequireMinRate.sol";
import { OnlyTakerTokenBalanceGte, OnlyTakerTokenBalanceNonZero, OnlyTakerTokenSupplyShareGte, OnlyTxOriginTokenBalanceNonZero } from "../instructions/common/TokenValidators.sol";
import { ValidateSeriesEpoch, ValidateSeriesEpochExternal } from "../instructions/common/ValidateSeriesEpoch.sol";
import { Extruction } from "../instructions/mixin/Extruction.sol";
import { FeeFlatIn } from "../instructions/mixin/FeeFlatIn.sol";
import { FeeProtocol } from "../instructions/mixin/FeeProtocol.sol";
import { AquaSettle } from "../instructions/settle/AquaSettle.sol";

import { Context } from "../libs/vm/VM.sol";

abstract contract AquaOpcodes is
    DynamicBalancesExternal,
    DecayExternal,
    ValidateSeriesEpochExternal
{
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
        else if (opcode == ValidateSeriesEpoch.opcode.asU8()) ValidateSeriesEpoch.exec(ctx, args);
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
