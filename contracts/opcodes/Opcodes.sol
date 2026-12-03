// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { ISwapVM } from "../interfaces/ISwapVM.sol";
import { IAqua } from "@1inch/aqua/contracts/interfaces/IAqua.sol";

import { IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";
import { Context } from "../libs/VM.sol";
import { Opcode } from "../libs/OpcodeList.sol";

import { SimpleSettle } from "../instructions/SimpleSettle.sol";
import { AquaSettle } from "../instructions/AquaSettle.sol";
import { Stop, Revert, Deadline, Salt } from "../instructions/Controls.sol";
import { Jump, JumpIfDirection, JumpIfTokenIn, JumpIfTokenOut } from "../instructions/Jumps.sol";
import { OnlyTakerTokenBalanceNonZero, OnlyTakerTokenBalanceGte, OnlyTakerTokenSupplyShareGte, OnlyTxOriginTokenBalanceNonZero } from "../instructions/TokenValidators.sol";
import { DynamicBalancesExternal, StaticBalances, DynamicBalances } from "../instructions/Balances.sol";
import { InvalidateBit, InvalidateTokenIn, InvalidateTokenOut, InvalidateBitExternal, InvalidateTokenInExternal, InvalidateTokenOutExternal } from "../instructions/Invalidators.sol";
import { XYCSwap } from "../instructions/XYCSwap.sol";
import { XYCConcentrateSwap } from "../instructions/XYCConcentrate.sol";
import { Decay, DecayExternal } from "../instructions/Decay.sol";
import { LimitSwap, LimitSwapFullAmount } from "../instructions/LimitSwap.sol";
import { RequireMinRate } from "../instructions/MinRate.sol";
import { DutchAuction } from "../instructions/DutchAuction.sol";
import { BaseFeeAdjuster } from "../instructions/BaseFeeAdjuster.sol";
import { FillGridAdjuster } from "../instructions/FillGridAdjuster.sol";
import { FeeFlatIn, FeeFlatOut } from "../instructions/FeeFlat.sol";
import { FeeProtocol, FeeProtocolSurplus } from "../instructions/FeeProtocol.sol";
import { Extruction } from "../instructions/Extruction.sol";
import { PeggedSwap } from "../instructions/PeggedSwap.sol";
import { ValidateSeriesEpoch, ValidateSeriesEpochExternal } from "../instructions/SeriesEpochManager.sol";
import { PrivateOrder, WhitelistCoequal, WhitelistSequential } from "../instructions/Whitelist.sol";
import { PiecewiseLinearSurcharge } from "../instructions/PiecewiseLinearSurcharge.sol";
import { OraclePriceAdjuster } from "../instructions/OraclePriceAdjuster.sol";

abstract contract Opcodes is
    DynamicBalancesExternal,
    DecayExternal,
    InvalidateBitExternal,
    InvalidateTokenInExternal,
    InvalidateTokenOutExternal,
    ValidateSeriesEpochExternal
{
    error UnknownOpcode(uint256 opcode);
    error UnknownSettlement(uint256 opcode);

    /// @notice Aqua, where Aqua makers keep their strategies' balances
    IAqua public immutable AQUA;
    /// @notice WETH, the settlements pay and unwrap native coin through it
    IWETH public immutable WETH;

    /// @param aqua Address of Aqua, AquaSettle settles through it
    /// @param weth Address of WETH, the settlements pay and unwrap native coin through it
    constructor(address aqua, address weth) {
        AQUA = IAqua(aqua);
        WETH = IWETH(weth);
    }

    /// @notice Settlement dispatcher, for the settlement the program starts with
    function _runSettlement(Context memory ctx) internal {
        (uint256 opcode, bytes calldata args) = ctx.settlement();
             if (opcode == SimpleSettle.opcode.asU8()) SimpleSettle.exec(ctx, args, address(WETH));
        else if (opcode == AquaSettle.opcode.asU8()) AquaSettle.exec(ctx, args, AQUA, address(WETH));
        else revert UnknownSettlement(opcode);
    }

    /// @notice Opcode direct dispatcher
    function _runOpcode(Context memory ctx, uint256 opcode, bytes calldata args) internal virtual {
             if (opcode == Stop.opcode.asU8()) Stop.exec(ctx, args);
        else if (opcode == Revert.opcode.asU8()) Revert.exec(ctx, args);
        else if (opcode == Salt.opcode.asU8()) Salt.exec(ctx, args);
        else if (opcode == Jump.opcode.asU8()) Jump.exec(ctx, args);
        else if (opcode == Extruction.opcode.asU8()) Extruction.exec(ctx, args);
        else if (opcode == Deadline.opcode.asU8()) Deadline.exec(ctx, args);
        else if (opcode == OnlyTakerTokenBalanceNonZero.opcode.asU8()) OnlyTakerTokenBalanceNonZero.exec(ctx, args);
        else if (opcode == OnlyTakerTokenBalanceGte.opcode.asU8()) OnlyTakerTokenBalanceGte.exec(ctx, args);
        else if (opcode == OnlyTakerTokenSupplyShareGte.opcode.asU8()) OnlyTakerTokenSupplyShareGte.exec(ctx, args);
        else if (opcode == OnlyTxOriginTokenBalanceNonZero.opcode.asU8()) OnlyTxOriginTokenBalanceNonZero.exec(ctx, args);
        else if (opcode == PrivateOrder.opcode.asU8()) PrivateOrder.exec(ctx, args);
        else if (opcode == WhitelistCoequal.opcode.asU8()) WhitelistCoequal.exec(ctx, args);
        else if (opcode == WhitelistSequential.opcode.asU8()) WhitelistSequential.exec(ctx, args);
        else if (opcode == JumpIfDirection.opcode.asU8()) JumpIfDirection.exec(ctx, args);
        else if (opcode == JumpIfTokenIn.opcode.asU8()) JumpIfTokenIn.exec(ctx, args);
        else if (opcode == JumpIfTokenOut.opcode.asU8()) JumpIfTokenOut.exec(ctx, args);
        else if (opcode == InvalidateBit.opcode.asU8()) InvalidateBit.exec(ctx, args);
        else if (opcode == InvalidateTokenIn.opcode.asU8()) InvalidateTokenIn.exec(ctx, args);
        else if (opcode == InvalidateTokenOut.opcode.asU8()) InvalidateTokenOut.exec(ctx, args);
        else if (opcode == ValidateSeriesEpoch.opcode.asU8()) ValidateSeriesEpoch.exec(ctx, args);
        else if (opcode == XYCSwap.opcode.asU8()) XYCSwap.exec(ctx, args);
        else if (opcode == XYCConcentrateSwap.opcode.asU8()) XYCConcentrateSwap.exec(ctx, args);
        else if (opcode == LimitSwap.opcode.asU8()) LimitSwap.exec(ctx, args);
        else if (opcode == LimitSwapFullAmount.opcode.asU8()) LimitSwapFullAmount.exec(ctx, args);
        else if (opcode == PeggedSwap.opcode.asU8()) PeggedSwap.exec(ctx, args);
        else if (opcode == FeeFlatIn.opcode.asU8()) FeeFlatIn.exec(ctx, args);
        else if (opcode == FeeFlatOut.opcode.asU8()) FeeFlatOut.exec(ctx, args);
        else if (opcode == FeeProtocol.opcode.asU8()) FeeProtocol.exec(ctx, args);
        else if (opcode == FeeProtocolSurplus.opcode.asU8()) FeeProtocolSurplus.exec(ctx, args);
        else if (opcode == StaticBalances.opcode.asU8()) StaticBalances.exec(ctx, args);
        else if (opcode == DynamicBalances.opcode.asU8()) DynamicBalances.exec(ctx, args);
        else if (opcode == DutchAuction.opcode.asU8()) DutchAuction.exec(ctx, args);
        else if (opcode == PiecewiseLinearSurcharge.opcode.asU8()) PiecewiseLinearSurcharge.exec(ctx, args);
        else if (opcode == Decay.opcode.asU8()) Decay.exec(ctx, args);
        else if (opcode == RequireMinRate.opcode.asU8()) RequireMinRate.exec(ctx, args);
        else if (opcode == OraclePriceAdjuster.opcode.asU8()) OraclePriceAdjuster.exec(ctx, args);
        else if (opcode == BaseFeeAdjuster.opcode.asU8()) BaseFeeAdjuster.exec(ctx, args);
        else if (opcode == FillGridAdjuster.opcode.asU8()) FillGridAdjuster.exec(ctx, args);
        else revert UnknownOpcode(opcode);
    }
}
