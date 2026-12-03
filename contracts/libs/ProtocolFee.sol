// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { ProtocolFee } from "./VM.sol";

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Encoded fee receiver and fee percentages
/// @dev Encoding: [address receiver, bytes6 _, uint24 surplusBps, uint24 feeBps]
type FeeReceiver is uint256;

library FeeReceiverLib {
    uint256 constant BPS = 1e7;

    function encode(address receiver, uint24 feeBps, uint24 surplusBps) internal pure returns (FeeReceiver) {
        return FeeReceiver.wrap((uint256(uint160(receiver)) << 96) | (uint256(surplusBps) << 24) | feeBps);
    }

    function decodeReceiver(FeeReceiver data) internal pure returns (address) {
        return address(uint160(FeeReceiver.unwrap(data) >> 96));
    }

    function decodeFeeBps(FeeReceiver data) internal pure returns (uint24) {
        return uint24(FeeReceiver.unwrap(data));
    }

    function decodeSurplusBps(FeeReceiver data) internal pure returns (uint24) {
        return uint24(FeeReceiver.unwrap(data) >> 24);
    }

    /// @notice Calculate final receiver fee amount
    /// @dev Expects non-zero totalFeeBps
    function resolve(
        FeeReceiver data,
        uint256 totalFeeAmount,
        uint24 totalFeeBps,
        uint256 surplusAmount
    ) internal pure returns (address receiver, uint256 fee) {
        uint24 feeBps = decodeFeeBps(data);
        uint24 surplusBps = decodeSurplusBps(data);

        receiver = decodeReceiver(data);
        fee = totalFeeAmount * feeBps / totalFeeBps + surplusAmount * surplusBps / BPS;
    }

    /// @dev Real initialization is held by FeeProtocol opcode, zero-pointer for Context initialization
    function init() internal pure returns (FeeReceiver[] memory array) { }
}

/// @notice Encoded fee receivers count, token to pay fee in flag, maker expected spend / receive for surplus calculation
/// @dev Encoding: [uint216 totalFeeAmount, uint24 totalFeeBps, bool isTokenIn, uint8 count]
type FeeMeta is uint256;

library FeeMetaLib {
    function encode(bool isTokenIn, uint8 count, uint24 totalFeeBps, uint216 totalFeeAmount) internal pure returns (FeeMeta) {
        return FeeMeta.wrap((uint256(totalFeeAmount) << 40) | (uint256(totalFeeBps) << 16) | (isTokenIn ? 0 : 256) | count);
    }

    function decodeIsTokenIn(FeeMeta data) internal pure returns (bool) {
        return (FeeMeta.unwrap(data) & 256) == 0;
    }

    function decodeIsTokenOut(FeeMeta data) internal pure returns (bool) {
        return (FeeMeta.unwrap(data) & 256) == 256;
    }

    function decodeCount(FeeMeta data) internal pure returns (uint8) {
        return uint8(FeeMeta.unwrap(data));
    }

    function decodeTotalFeeBps(FeeMeta data) internal pure returns (uint24) {
        return uint24(FeeMeta.unwrap(data) >> 16);
    }

    function decodeTotalFeeAmount(FeeMeta data) internal pure returns (uint216) {
        return uint216(FeeMeta.unwrap(data) >> 40);
    }

    /// @dev Real initialization is held by FeeProtocol opcode, empty for Context initialization
    function init() internal pure returns (FeeMeta meta) { }
}

/// @notice The protocol fees the settlements pay during the transfers phase
/// @dev Split of totalFeeAmount by receivers may cause dust left, the dust goes to the maker
///   This might cause super-additive behavior at extremely low-liquidity AMM positions processing fees in token out
///   Surplus amount is decreased by the dust favoring maker
library ProtocolFeeLib {
    /// @notice How many receivers take the tokenIn fees, zero when the fees are in tokenOut or there are none
    function countIn(ProtocolFee memory data) internal pure returns (uint256) {
        return FeeMetaLib.decodeIsTokenIn(data.meta) ? FeeMetaLib.decodeCount(data.meta) : 0;
    }

    /// @notice How many receivers take the tokenOut fees, zero when the fees are in tokenIn or there are none
    function countOut(ProtocolFee memory data) internal pure returns (uint256) {
        return FeeMetaLib.decodeIsTokenOut(data.meta) ? FeeMetaLib.decodeCount(data.meta) : 0;
    }

    /// @notice The `i`-th receiver's fee in tokenIn, taken out of `amountIn`
    function resolveIn(ProtocolFee memory data, uint256 i, uint256 amountIn) internal pure returns (address receiver, uint256 fee) {
        uint256 totalFeeAmountMax = FeeMetaLib.decodeTotalFeeAmount(data.meta);
        uint256 surplusIn;
        uint256 realIn = amountIn - totalFeeAmountMax;
        unchecked { if (realIn > data.surplusEstimation) surplusIn = realIn - data.surplusEstimation; }
        return FeeReceiverLib.resolve(data.receivers[i], totalFeeAmountMax, FeeMetaLib.decodeTotalFeeBps(data.meta), surplusIn);
    }

    /// @notice The `i`-th receiver's fee in tokenOut, paid on top of `amountOut`
    function resolveOut(ProtocolFee memory data, uint256 i, uint256 amountOut) internal pure returns (address receiver, uint256 fee) {
        uint256 totalFeeAmountMax = FeeMetaLib.decodeTotalFeeAmount(data.meta);
        uint256 surplusOut;
        uint256 realOut = amountOut + totalFeeAmountMax;
        unchecked { if (data.surplusEstimation > realOut) surplusOut = data.surplusEstimation - realOut; }
        return FeeReceiverLib.resolve(data.receivers[i], totalFeeAmountMax, FeeMetaLib.decodeTotalFeeBps(data.meta), surplusOut);
    }
}
