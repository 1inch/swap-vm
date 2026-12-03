// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { DynamicBalances } from "../../contracts/instructions/amm/DynamicBalances.sol";
import { XYCSwap } from "../../contracts/instructions/amm/XYCSwap.sol";
import { StaticBalances } from "../../contracts/instructions/limit/StaticBalances.sol";
import { FeeFlatIn } from "../../contracts/instructions/mixin/FeeFlatIn.sol";
import { FeeFlatOut } from "../../contracts/instructions/mixin/FeeFlatOut.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";

import { DeployCode, SwapVMRouterDebug, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";

import { FeeBuilders } from "./utils/FeeBuilders.sol";

uint256 constant ONE = 1e18;
uint256 constant BPS = 1e7;

contract ProtocolFeeTest is Test {
    using Math for uint256;

    SwapVMRouterDebug public swapVM;
    TraitsHelper internal orders;
    address public tokenA;
    address public tokenB;

    address public maker;
    uint256 public makerPrivateKey;
    address public taker = makeAddr("taker");
    address public protocolFeeRecipient;

    function setUp() public {
        // Setup maker with known private key for signing
        makerPrivateKey = 0x1234;
        maker = vm.addr(makerPrivateKey);

        // Deploy SwapVM router
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.SwapVMRouterDebug(address(0), address(0), address(this), "SwapVM", "1.0.0");

        // Deploy mock tokens
        tokenA = address(new TokenMock("Token I", "TKI"));
        tokenB = address(new TokenMock("Token J", "TKJ"));
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);

        // Setup initial balances
        TokenMock(tokenA).mint(maker, 1000e18);
        TokenMock(tokenB).mint(maker, 1000e18);
        TokenMock(tokenA).mint(taker, 1000e18);
        TokenMock(tokenB).mint(taker, 1000e18);

        // Approve SwapVM to spend tokens
        vm.prank(maker);
        TokenMock(tokenA).approve(address(swapVM), type(uint256).max);
        vm.prank(maker);
        TokenMock(tokenB).approve(address(swapVM), type(uint256).max);

        vm.prank(taker);
        TokenMock(tokenA).approve(address(swapVM), type(uint256).max);
        vm.prank(taker);
        TokenMock(tokenB).approve(address(swapVM), type(uint256).max);

        protocolFeeRecipient = vm.addr(0x8888);
    }

    struct MakerSetup {
        uint256 balanceA;
        uint256 balanceB;
        uint24 protocolFeeBps;
        uint24 flatInFeeBps;
        uint24 flatOutFeeBps;
    }

    function _createOrder(MakerSetup memory setup) internal view returns (ISwapVM.Order memory order, bytes memory signature) {
        return _createOrderWithFeeType(setup, false); // default: protocol fee on amountOut
    }

    function _createOrderWithFeeType(MakerSetup memory setup, bool protocolFeeOnAmountIn) internal view returns (ISwapVM.Order memory order, bytes memory signature) {
        bytes memory programBytes = bytes.concat(
            // 0. Apply protocol fee (optional)
            setup.protocolFeeBps > 0 ? (
                protocolFeeOnAmountIn
                    ? FeeBuilders.protocolFeeIn(setup.protocolFeeBps, protocolFeeRecipient)
                    : FeeBuilders.protocolFeeOut(setup.protocolFeeBps, protocolFeeRecipient)
            ) : bytes(""),
            // 1. Set initial token balances
            DynamicBalances.build(setup.balanceA, setup.balanceB),
            // 2. Apply flat feeIn (optional)
            setup.flatInFeeBps > 0 ? FeeFlatIn.build(setup.flatInFeeBps) : bytes(""),
            // 3. Apply flat feeOut (optional)
            setup.flatOutFeeBps > 0 ? FeeFlatOut.build(setup.flatOutFeeBps) : bytes(""),
            // 4. Perform the swap
            XYCSwap.build()
        );

        return _createOrderWithProgram(programBytes);
    }

    function _createOrderWithProgram(bytes memory programBytes) internal view returns (ISwapVM.Order memory order, bytes memory signature) {
        // === Create Order ===
        order = orders.MakerTraitsLibBuild(TraitsHelper.MakerTraitsLibArgs({
            maker: maker,
            tokenA: tokenA,
            tokenB: tokenB,
            shouldUnwrapWeth: false,
            useAquaInsteadOfSignature: false,
            usePermit2: false,
            allowZeroAmountIn: false,
            receiver: address(0),
            program: programBytes
        }));

        bytes32 orderHash = swapVM.hash(order);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(makerPrivateKey, orderHash);
        signature = abi.encodePacked(r, s, v);
    }

    struct TakerSetup {
        bool isExactIn;
    }

    function _quotingTakerData(TakerSetup memory takerSetup) internal view returns (bytes memory takerData) {
        return orders.TakerTraitsLibBuild(TraitsHelper.TakerTraitsLibArgs({
            taker: taker,
            isExactIn: takerSetup.isExactIn,
            shouldUnwrapWeth: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: true,
            allowPartialFill: false,
            usePermit2: false,
            threshold: "",
            to: address(0),
            hasPreTransferInCallback: false,
            signature: ""
        }));
    }

    function _swappingTakerData(bytes memory takerData, bytes memory signature) internal view returns (bytes memory) {
        // Just need to rebuild the takerData with signature for swapping
        // Since the original takerData was built for quoting (with empty signature),
        // we need to extract the isExactIn flag first (first two bytes contain flags)
        bool isExactIn = (uint8(takerData[21]) & 0x01) != 0; // flags are bytes 20-21 of the traits header

        return orders.TakerTraitsLibBuild(TraitsHelper.TakerTraitsLibArgs({
            taker: taker,
            isExactIn: isExactIn,
            shouldUnwrapWeth: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: true,
            allowPartialFill: false,
            usePermit2: false,
            threshold: "",
            to: address(0),
            hasPreTransferInCallback: false,
            signature: signature
        }));
    }

    function test_ProtocolFee_Only_ExactIn_ReceivedByRecipient() public {
        // Creating order
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0,
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrder(setup);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: true }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountIn = 10e18;
        vm.prank(taker);
        (, uint256 amountOut,) = swapVM.swap(order, amountIn, exactInTakerDataSwap);

        // Expected amount should be calculated from amountOut after fee deduction
        // NOTE: swap(...) returns amountOut after fee deduction
        uint256 expectedProtocolFee = (amountOut * setup.protocolFeeBps) / BPS;
        uint256 actualProtocolFee = TokenMock(tokenB).balanceOf(protocolFeeRecipient);
        assertEq(actualProtocolFee, expectedProtocolFee, "Protocol fee recipient should receive correct fee amount");
    }

    function test_ProtocolFee_Only_ExactOut_ReceivedByRecipient() public {
        // Creating order
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0,
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrder(setup);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: false }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountOut = 50e18;
        vm.prank(taker);
        (, uint256 amountOutAfterFee,) = swapVM.swap(order, amountOut, exactInTakerDataSwap);

        // Expected amount should be calculated from amountOut after fee deduction
        // NOTE: swap(...) returns amountOut after fee deduction
        uint256 expectedProtocolFee = (amountOutAfterFee * setup.protocolFeeBps) / BPS;
        uint256 actualProtocolFee = TokenMock(tokenB).balanceOf(protocolFeeRecipient);
        uint256 expectedTotalAmountOut = amountOut * (BPS + setup.protocolFeeBps) / BPS;

        assertEq(actualProtocolFee, expectedProtocolFee, "Protocol fee recipient should receive correct fee amount");
        assertEq(amountOutAfterFee + actualProtocolFee, expectedTotalAmountOut, "Total amountOut should equal received amountOut plus protocol fee");
    }

    function test_ProtocolFee_ExactIn_WithFlatFeeGivesWorseRate() public {
        // Creating order
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0,
            flatOutFeeBps: 0.05e7 // 5% flat fee
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrder(setup);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: true }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountIn = 10e18;
        vm.prank(taker);
        (, uint256 amountOut,) = swapVM.swap(order, amountIn, exactInTakerDataSwap);

        // Fee application order (actual execution order):
        // 1. XYC swap computes rawAmountOut
        // 2. flatFeeOut is applied: afterFlat = rawAmountOut * (1 - flatFee%)
        // 3. protocolFeeOut is applied: amountOut = afterFlat / (1 + protocolFee%)
        //
        // So protocol fee is computed from the amount AFTER flat fee is applied.
        // protocolFee = afterFlat * protocolFee% / (1 + protocolFee%)
        //
        // Simplified: protocolFee = amountOut * protocolFee%

        uint256 expectedProtocolFee = amountOut * setup.protocolFeeBps / BPS;
        uint256 actualProtocolFee = TokenMock(tokenB).balanceOf(protocolFeeRecipient);

        assertEq(actualProtocolFee, expectedProtocolFee, "Protocol fee recipient should receive correct fee amount");

        // Check that amountOut with only flat fee is greater than amountOut with both fees
        setup.protocolFeeBps = 0;
        (ISwapVM.Order memory orderWithFlatFee,) = _createOrder(setup);
        (, uint256 amountOutWithOnlyFlatFee,) = swapVM.asView().quote(orderWithFlatFee, amountIn, exactInTakerData);
        assertGt(amountOutWithOnlyFlatFee, amountOut, "Amount out with only flat fee should be greater than amount out with both fees");
    }

    function test_ProtocolFee_ExactOut_WithFlatFeeGivesWorseRate() public {
        // Creating order
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0.05e7, // 5% flat fee
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrder(setup);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: false }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountOut = 50e18;
        vm.prank(taker);
        (uint256 amountInAfterBothFee, uint256 amountOutAfterBothFee,) = swapVM.swap(order, amountOut, exactInTakerDataSwap);

        // FlatFee is applied on amountIn for exactOut swaps, ProtocolFee on amountOut
        uint256 expectedProtocolFee = (amountOutAfterBothFee * setup.protocolFeeBps) / BPS;
        uint256 actualProtocolFee = TokenMock(tokenB).balanceOf(protocolFeeRecipient);
        uint256 expectedTotalAmountOut = amountOut * (BPS + setup.protocolFeeBps) / BPS;

        assertEq(actualProtocolFee, expectedProtocolFee, "Protocol fee recipient should receive correct fee amount");
        assertEq(amountOutAfterBothFee + actualProtocolFee, expectedTotalAmountOut, "Total amountOut should equal received amountOut plus protocol fee");

        // XYC exactOut(55e18) with balances(100e18, 200e18) = 37931034482758620690
        uint256 xycAmountIn = 37931034482758620690;
        uint256 expectedFlatFee = (xycAmountIn * setup.flatInFeeBps).ceilDiv(BPS - setup.flatInFeeBps);
        assertEq(amountInAfterBothFee, xycAmountIn + expectedFlatFee, "Total amountIn should equal paid amountIn plus flat fee");

        // Check that amountIn with only flat fee is less than amountIn with both fees
        setup.protocolFeeBps = 0;
        (ISwapVM.Order memory orderWithFlatFee,) = _createOrder(setup);
        (uint256 amountInAfterFlatFee,,) = swapVM.asView().quote(orderWithFlatFee, amountOut, exactInTakerData);
        assertLt(amountInAfterFlatFee, amountInAfterBothFee, "Only flat fee should result in lower amountIn than both fees");
    }

    // ========== FeeFlat -> FeeProtocol ordering ==========

    function test_ProtocolFeeAfterFlatFeeIn_ExactIn() public {
        uint256 balanceIn = 100e18;
        uint256 balanceOut = 200e18;
        uint256 amountIn = 100e18;
        uint24 flatFeeBps = 0.20e7;
        uint24 protocolFeeBps = 0.05e7;

        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithProgram(bytes.concat(
            StaticBalances.build(balanceIn, balanceOut),
            FeeFlatIn.build(flatFeeBps),
            FeeBuilders.protocolFeeIn(protocolFeeBps, protocolFeeRecipient),
            XYCSwap.build()
        ));

        bytes memory takerData = _swappingTakerData(
            _quotingTakerData(TakerSetup({ isExactIn: true })),
            signature
        );

        vm.prank(taker);
        (uint256 actualAmountIn, uint256 amountOut,) = swapVM.swap(order, amountIn, takerData);

        uint256 flatFee = amountIn * flatFeeBps / BPS;
        uint256 amountInAfterFlatFee = amountIn - flatFee;
        uint256 protocolFee = amountInAfterFlatFee * protocolFeeBps / (BPS + protocolFeeBps);
        uint256 effectiveAmountIn = amountInAfterFlatFee - protocolFee;

        assertEq(actualAmountIn, amountIn);
        assertEq(TokenMock(tokenA).balanceOf(protocolFeeRecipient), protocolFee);
        assertEq(amountOut, balanceOut * effectiveAmountIn / (balanceIn + effectiveAmountIn));
    }

    function test_ProtocolFeeAfterFlatFeeOut_ExactIn() public {
        uint256 balanceIn = 100e18;
        uint256 balanceOut = 200e18;
        uint256 amountIn = 100e18;
        uint24 flatFeeBps = 0.20e7;
        uint24 protocolFeeBps = 0.05e7;

        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithProgram(bytes.concat(
            StaticBalances.build(balanceIn, balanceOut),
            FeeFlatOut.build(flatFeeBps),
            FeeBuilders.protocolFeeOut(protocolFeeBps, protocolFeeRecipient),
            XYCSwap.build()
        ));

        bytes memory takerData = _swappingTakerData(
            _quotingTakerData(TakerSetup({ isExactIn: true })),
            signature
        );

        vm.prank(taker);
        (, uint256 amountOut,) = swapVM.swap(order, amountIn, takerData);

        uint256 rawAmountOut = balanceOut * amountIn / (balanceIn + amountIn);
        uint256 protocolFee = rawAmountOut * protocolFeeBps / (BPS + protocolFeeBps);
        uint256 amountOutAfterProtocolFee = rawAmountOut - protocolFee;
        uint256 flatFee = (amountOutAfterProtocolFee * flatFeeBps).ceilDiv(BPS);

        assertEq(TokenMock(tokenB).balanceOf(protocolFeeRecipient), protocolFee);
        assertEq(amountOut, amountOutAfterProtocolFee - flatFee);
    }

    // ========== Protocol Fee AmountIn Tests ==========

    function test_ProtocolFeeAmountIn_ExactIn_ReceivedByRecipient() public {
        // Creating order with protocol fee on amountIn
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0,
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithFeeType(setup, true);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: true }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountIn = 10e18;

        vm.prank(taker);
        (uint256 actualAmountIn, uint256 amountOut,) = swapVM.swap(order, amountIn, exactInTakerDataSwap);

        // Protocol fee is collected from tokenIn (tokenA)
        uint256 actualProtocolFee = TokenMock(tokenA).balanceOf(protocolFeeRecipient);

        // Verify fee was collected (non-zero)
        assertGt(actualProtocolFee, 0, "Protocol fee should be collected from tokenIn");

        // ExactIn: taker always pays exactly the specified amountIn (fee carved out of maker receipt)
        assertEq(actualAmountIn, amountIn, "actualAmountIn should equal requested amountIn");

        // Verify amountOut is less than without fee (due to fee deduction from effective amountIn)
        uint256 noFeeAmountOut = setup.balanceB * amountIn / (setup.balanceA + amountIn);
        assertLt(amountOut, noFeeAmountOut, "AmountOut should be less with protocol fee on amountIn");
    }

    function test_ProtocolFeeAmountIn_ExactOut_ReceivedByRecipient() public {
        // Creating order with protocol fee on amountIn
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% fee
            flatInFeeBps: 0,
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithFeeType(setup, true);

        bytes memory exactOutTakerData = _quotingTakerData(TakerSetup({ isExactIn: false }));
        bytes memory exactOutTakerDataSwap = _swappingTakerData(exactOutTakerData, signature);

        uint256 amountOut = 50e18;
        vm.prank(taker);
        (uint256 actualAmountIn, uint256 actualAmountOut,) = swapVM.swap(order, amountOut, exactOutTakerDataSwap);

        // For ExactOut with protocol fee on amountIn:
        // feeAmount = baseAmountIn * feeBps / BPS
        // totalAmountIn = baseAmountIn + feeAmount
        uint256 actualProtocolFee = TokenMock(tokenA).balanceOf(protocolFeeRecipient);

        // Calculate expected values
        uint256 baseAmountIn = setup.balanceA * amountOut / (setup.balanceB - amountOut);
        uint256 expectedProtocolFee = baseAmountIn * setup.protocolFeeBps / BPS;
        uint256 expectedTotalAmountIn = baseAmountIn + expectedProtocolFee;

        assertApproxEqAbs(actualProtocolFee, expectedProtocolFee, 1, "Protocol fee recipient should receive correct fee from tokenIn");
        assertApproxEqAbs(actualAmountIn, expectedTotalAmountIn, 1, "Taker should pay amountIn plus protocol fee");
        assertEq(actualAmountOut, amountOut, "AmountOut should match requested amount");
    }

    function test_ProtocolFeeAmountIn_WithFlatFeeIn_ExactIn() public {
        // Creating order with both flat fee and protocol fee on amountIn
        MakerSetup memory setup = MakerSetup({
            balanceA: 100e18,
            balanceB: 200e18,
            protocolFeeBps: 0.10e7, // 10% protocol fee
            flatInFeeBps: 0.05e7,  // 5% flat fee
            flatOutFeeBps: 0
        });
        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithFeeType(setup, true);

        bytes memory exactInTakerData = _quotingTakerData(TakerSetup({ isExactIn: true }));
        bytes memory exactInTakerDataSwap = _swappingTakerData(exactInTakerData, signature);

        uint256 amountIn = 10e18;
        vm.prank(taker);
        (, uint256 amountOut,) = swapVM.swap(order, amountIn, exactInTakerDataSwap);

        // Both fees applied to amountIn
        uint256 protocolFee = TokenMock(tokenA).balanceOf(protocolFeeRecipient);

        // Verify protocol fee was collected (non-zero)
        assertGt(protocolFee, 0, "Protocol fee should be collected");

        // Verify amountOut is less than no-fee swap
        uint256 noFeeAmountOut = setup.balanceB * amountIn / (setup.balanceA + amountIn);
        assertLt(amountOut, noFeeAmountOut, "AmountOut should be less with both fees applied");
    }

    function testFuzz_ProtocolFeeAmountIn_MaxFee_MakerStillReceivesNonZero(uint256 balanceA, uint256 balanceB) public {
        balanceA = bound(balanceA, 1, 1000e18);
        balanceB = bound(balanceB, BPS + 1, 1000e18);

        (ISwapVM.Order memory order, bytes memory signature) = _createOrderWithProgram(bytes.concat(
            StaticBalances.build(balanceA, balanceB),
            FeeBuilders.protocolFlatSurplusIn(uint24(BPS - 1), uint24(BPS - 1), protocolFeeRecipient, 0),
            XYCSwap.build()
        ));

        bytes memory takerData = _swappingTakerData(
            _quotingTakerData(TakerSetup({ isExactIn: true })),
            signature
        );

        uint256 makerBalanceBefore = TokenMock(tokenA).balanceOf(maker);
        uint256 feeRecipientBefore = TokenMock(tokenA).balanceOf(protocolFeeRecipient);

        vm.prank(taker);
        (uint256 actualAmountIn, uint256 amountOut,) = swapVM.swap(order, balanceA, takerData);

        uint256 makerReceived = TokenMock(tokenA).balanceOf(maker) - makerBalanceBefore;
        uint256 feeReceived = TokenMock(tokenA).balanceOf(protocolFeeRecipient) - feeRecipientBefore;

        assertEq(actualAmountIn, balanceA);
        assertGt(amountOut, 0);
        assertEq(makerReceived + feeReceived, balanceA);
        assertGt(makerReceived, 0, "Maker always receives non-zero net amountIn even at max fee and surplus bps");
    }
}
