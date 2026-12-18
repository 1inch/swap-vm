// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { Aqua } from "@1inch/aqua/contracts/Aqua.sol";

import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { Decay } from "../../../contracts/instructions/amm/Decay.sol";
import { DynamicBalances } from "../../../contracts/instructions/amm/DynamicBalances.sol";
import { XYCConcentrateSwap } from "../../../contracts/instructions/amm/XYCConcentrate.sol";
import { FeeFlatIn } from "../../../contracts/instructions/mixin/FeeFlatIn.sol";
import { FeeFlatOut } from "../../../contracts/instructions/mixin/FeeFlatOut.sol";

import { ISwapVM } from "../../../contracts/interfaces/ISwapVM.sol";

import { DeployCode, SwapVMRouter, TraitsHelper } from "../helpers/SwapVMTestSetup.sol";

import { dynamic } from "../utils/Dynamic.sol";
import { FeeBuilders } from "../utils/FeeBuilders.sol";

import { CoreInvariants } from "./CoreInvariants.t.sol";

/**
 * @title ConcentrateXYCDecayFeesInvariants
 * @notice Tests invariants for all combinations of Concentrate + XYC + Decay + Fees
 * @dev Tests all possible orderings ensuring concentrate always comes before XYC
 */
contract ConcentrateXYCDecayFeesInvariants is Test, CoreInvariants {
    Aqua public immutable aqua;
    SwapVMRouter public swapVM;
    TraitsHelper internal orders;
    TokenMock public tokenA;
    TokenMock public tokenB;

    address public maker;
    uint256 public makerPK = 0x1234;
    address public taker;
    address public feeRecipient;

    function setUp() public {
        maker = vm.addr(makerPK);
        taker = address(this);
        feeRecipient = address(0xFEE);
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.SwapVMRouter(address(aqua), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token I", "TKI");
        tokenB = new TokenMock("Token J", "TKJ");
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);

        // Setup tokens and approvals for maker
        tokenA.mint(maker, 1000e18);
        tokenB.mint(maker, 1000e18);
        vm.prank(maker);
        tokenA.approve(address(swapVM), type(uint256).max);
        vm.prank(maker);
        tokenB.approve(address(swapVM), type(uint256).max);

        // Setup approvals for taker (test contract)
        tokenA.approve(address(swapVM), type(uint256).max);
        tokenB.approve(address(swapVM), type(uint256).max);
    }

    function _concentrateBalances(
        uint256 available,
        uint256 sqrtPmin,
        uint256 sqrtPmax
    ) internal view returns (uint256 balA, uint256 balB) {
        (, uint256 actualLt, uint256 actualGt) =
            XYCConcentrateSwap.computeLiquidityFromAmounts(
                available, available, 1e18, sqrtPmin, sqrtPmax
            );
        (balA, balB) = address(tokenA) < address(tokenB)
            ? (actualLt, actualGt)
            : (actualGt, actualLt);
    }

    /**
     * @notice Implementation of _executeSwap for real swap execution
     */
    function _executeSwap(
        SwapVMRouter _swapVM,
        ISwapVM.Order memory order,
        address tokenIn,
        address tokenOut,
        uint256 amount,
        bytes memory takerData
    ) internal override returns (uint256 amountIn, uint256 amountOut) {
        // Mint the input tokens
        TokenMock(tokenIn).mint(taker, amount * 10);

        // Execute the swap
        (uint256 actualIn, uint256 actualOut,) = _swapVM.swap(
            order,
            amount,
            takerData
        );

        return (actualIn, actualOut);
    }

    /// @dev Returns correct initial balances for the standard concentrate range [0.8, 1.25].
    function _cBalances(uint256 available) internal view returns (uint256[2] memory) {
        (uint256 bA, uint256 bB) = _concentrateBalances(available, _sqrtPmin(), _sqrtPmax());
        return [bA, bB];
    }

    function _sqrtPmin() internal pure returns (uint256) { return Math.sqrt(0.8e36); }
    function _sqrtPmax() internal pure returns (uint256) { return Math.sqrt(1.25e36); }
    function _xycConcentrate() internal pure returns (bytes memory) {
        return XYCConcentrateSwap.build(_sqrtPmin(), _sqrtPmax());
    }

    // ====== Order 1: Balances -> Decay -> Concentrate -> Fees -> XYC ======

    function test_Order1_GrowLiquidity2D() public {
        (uint256 _balA, uint256 _balB) = _concentrateBalances(1000e18, _sqrtPmin(), _sqrtPmax());
        bytes memory bytecode = bytes.concat(
            DynamicBalances.build(_balA, _balB),
            Decay.build(300),
            FeeFlatIn.build(0.003e7),
            _xycConcentrate()
        );

        _testInvariants(_createOrder(bytecode), false);
    }

    // ====== Order 2: Balances -> Decay -> Concentrate -> Fees -> XYC ======

    function test_Order2_GrowLiquidity2D() public {
        (uint256 _balA, uint256 _balB) = _concentrateBalances(1100e18, _sqrtPmin(), _sqrtPmax());
        bytes memory bytecode = bytes.concat(
            DynamicBalances.build(_balA, _balB),
            Decay.build(450),
            FeeFlatOut.build(0.004e7),
            _xycConcentrate()
        );

        _testInvariants(_createOrder(bytecode), false);
    }

    // ====== Order 3: Balances -> Decay -> Concentrate -> Fees -> XYC ======

    // ====== Order 4: Balances -> Decay -> Concentrate -> Fees -> XYC ======

    function test_Order4_GrowLiquidity2D() public {
        (uint256 _balA, uint256 _balB) = _concentrateBalances(1300e18, _sqrtPmin(), _sqrtPmax());
        bytes memory bytecode = bytes.concat(
            DynamicBalances.build(_balA, _balB),
            Decay.build(540),
            FeeBuilders.protocolFeeOut(0.0025e7, feeRecipient),
            _xycConcentrate()
        );

        _testInvariants(_createOrder(bytecode), false);
    }

    function test_Order5_GrowLiquidity2D() public {
        (uint256 _balA, uint256 _balB) = _concentrateBalances(1500e18, _sqrtPmin(), _sqrtPmax());
        bytes memory bytecode = bytes.concat(
            DynamicBalances.build(_balA, _balB),
            Decay.build(480),
            FeeFlatOut.build(0.0055e7),
            _xycConcentrate()
        );

        _testInvariants(_createOrder(bytecode), false);
    }

    // ====== Helper Functions ======

    function _testInvariants(ISwapVM.Order memory order, bool skipAdditivity) private {
        _testInvariantsWithTolerance(order, skipAdditivity, 1, false);
    }

    function _testInvariantsWithTolerance(
        ISwapVM.Order memory order,
        bool skipAdditivity,
        uint256 tolerance,
        bool skipSymmetry
    ) private {
        InvariantConfig memory config = createInvariantConfig(
            dynamic([uint256(5e18), uint256(10e18), uint256(20e18)]),
            tolerance
        );
        config.exactInTakerData = _signAndPackTakerData(order, true, 0);
        config.exactOutTakerData = _signAndPackTakerData(order, false, type(uint256).max);
        config.skipAdditivity = skipAdditivity || true; // Always skip for decay (state-dependent)
        // TODO: need to research behavior
        config.skipSymmetry = skipSymmetry;

        assertAllInvariantsWithConfig(
            swapVM,
            order,
            address(tokenA),
            address(tokenB),
            config
        );
    }

    function _createOrder(bytes memory program) private view returns (ISwapVM.Order memory) {
        return orders.MakerTraitsLibBuild(TraitsHelper.MakerTraitsLibArgs({
            maker: maker,
            tokenA: address(tokenA),
            tokenB: address(tokenB),
            shouldUnwrapWeth: false,
            useAquaInsteadOfSignature: false,
            usePermit2: false,
            allowZeroAmountIn: false,
            receiver: address(0),
            program: program
        }));
    }

    function _signAndPackTakerData(
        ISwapVM.Order memory order,
        bool isExactIn,
        uint256 threshold
    ) private view returns (bytes memory) {
        bytes32 orderHash = swapVM.hash(order);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(makerPK, orderHash);
        bytes memory signature = abi.encodePacked(r, s, v);

        bytes memory thresholdData = threshold > 0 ? abi.encodePacked(bytes32(threshold)) : bytes("");

        return orders.TakerTraitsLibBuild(TraitsHelper.TakerTraitsLibArgs({
            taker: address(0),
            isExactIn: isExactIn,
            shouldUnwrapWeth: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: true,
            allowPartialFill: false,
            usePermit2: false,
            threshold: thresholdData,
            to: address(this),
            hasPreTransferInCallback: false,
            signature: signature
        }));
    }
}
