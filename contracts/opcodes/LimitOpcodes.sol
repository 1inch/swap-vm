// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { ISwapVM } from "../interfaces/ISwapVM.sol";
import { IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";
import { Context } from "../libs/VM.sol";
import { Opcode } from "../libs/OpcodeList.sol";
import { TakerTraits } from "../libs/TakerTraits.sol";

import { SimpleSettle } from "../instructions/SimpleSettle.sol";
import { Deadline, Salt } from "../instructions/Controls.sol";
import { Jump, JumpIfDirection } from "../instructions/Jumps.sol";
import { OnlyTakerTokenBalanceNonZero, OnlyTakerTokenBalanceGte, OnlyTakerTokenSupplyShareGte, OnlyTxOriginTokenBalanceNonZero } from "../instructions/TokenValidators.sol";
import { StaticBalances } from "../instructions/Balances.sol";
import { InvalidateBit, InvalidateTokenIn, InvalidateTokenOut, InvalidateBitExternal, InvalidateTokenInExternal, InvalidateTokenOutExternal } from "../instructions/Invalidators.sol";
import { LimitSwap, LimitSwapFullAmount } from "../instructions/LimitSwap.sol";
import { RequireMinRate } from "../instructions/MinRate.sol";
import { BaseFeeAdjuster } from "../instructions/BaseFeeAdjuster.sol";
import { FillGridAdjuster } from "../instructions/FillGridAdjuster.sol";
import { FeeProtocol, FeeProtocolSurplus } from "../instructions/FeeProtocol.sol";
import { Extruction } from "../instructions/Extruction.sol";
import { ValidateSeriesEpoch, ValidateSeriesEpochExternal } from "../instructions/SeriesEpochManager.sol";
import { PrivateOrder, WhitelistCoequal } from "../instructions/Whitelist.sol";
import { PiecewiseLinearSurcharge } from "../instructions/PiecewiseLinearSurcharge.sol";
import { OraclePriceAdjuster } from "../instructions/OraclePriceAdjuster.sol";

abstract contract LimitOpcodes is
    InvalidateBitExternal,
    InvalidateTokenInExternal,
    InvalidateTokenOutExternal,
    ValidateSeriesEpochExternal
{
    error UnknownOpcode(uint256 opcode);
    error UnknownSettlement(uint256 opcode);

    /// @notice WETH, SimpleSettle pays and unwraps native coin through it
    IWETH public immutable WETH;

    /// @param weth Address of WETH, SimpleSettle pays and unwraps native coin through it
    constructor(address weth) {
        WETH = IWETH(weth);
    }

    /// @notice Settlement dispatcher, for the settlement the program starts with
    function _runSettlement(Context memory ctx) internal {
        (uint256 opcode, bytes calldata args) = ctx.settlement();
             if (opcode == SimpleSettle.opcode.asU8()) SimpleSettle.exec(ctx, args, address(WETH));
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
        else if (opcode == StaticBalances.opcode.asU8()) StaticBalances.exec(ctx, args);
        else if (opcode == InvalidateBit.opcode.asU8()) InvalidateBit.exec(ctx, args);
        else if (opcode == InvalidateTokenIn.opcode.asU8()) InvalidateTokenIn.exec(ctx, args);
        else if (opcode == InvalidateTokenOut.opcode.asU8()) InvalidateTokenOut.exec(ctx, args);
        else if (opcode == ValidateSeriesEpoch.opcode.asU8()) ValidateSeriesEpoch.exec(ctx, args);
        else if (opcode == PrivateOrder.opcode.asU8()) PrivateOrder.exec(ctx, args);
        else if (opcode == LimitSwap.opcode.asU8()) LimitSwap.exec(ctx, args);
        else if (opcode == LimitSwapFullAmount.opcode.asU8()) LimitSwapFullAmount.exec(ctx, args);
        else if (opcode == PiecewiseLinearSurcharge.opcode.asU8()) PiecewiseLinearSurcharge.exec(ctx, args);
        else if (opcode == BaseFeeAdjuster.opcode.asU8()) BaseFeeAdjuster.exec(ctx, args);
        else if (opcode == OraclePriceAdjuster.opcode.asU8()) OraclePriceAdjuster.exec(ctx, args);
        else if (opcode == FillGridAdjuster.opcode.asU8()) FillGridAdjuster.exec(ctx, args);
        else if (opcode == FeeProtocol.opcode.asU8()) FeeProtocol.exec(ctx, args);
        else if (opcode == FeeProtocolSurplus.opcode.asU8()) FeeProtocolSurplus.exec(ctx, args);
        else if (opcode == WhitelistCoequal.opcode.asU8()) WhitelistCoequal.exec(ctx, args);
        else if (opcode == RequireMinRate.opcode.asU8()) RequireMinRate.exec(ctx, args);
        else if (opcode == Extruction.opcode.asU8()) Extruction.exec(ctx, args);
        else revert UnknownOpcode(opcode);
    }
}
