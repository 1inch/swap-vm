// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { SafeCast } from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { Deadline, Salt } from "../../contracts/instructions/common/Controls.sol";
import { Jump } from "../../contracts/instructions/common/Jumps.sol";
import { PrivateOrder } from "../../contracts/instructions/common/PrivateOrder.sol";
import { OnlyTakerTokenBalanceNonZero } from "../../contracts/instructions/common/TokenValidators.sol";
import { Whitelist } from "../../contracts/instructions/common/Whitelist.sol";
import { BaseFeeAdjuster } from "../../contracts/instructions/limit/BaseFeeAdjuster.sol";
import { FillGridAdjuster } from "../../contracts/instructions/limit/FillGridAdjuster.sol";
import { InvalidateBit } from "../../contracts/instructions/limit/InvalidateBit.sol";
import { InvalidateTokenIn, InvalidateTokenOut } from "../../contracts/instructions/limit/InvalidateToken.sol";
import { LimitSwap, LimitSwapFullAmount } from "../../contracts/instructions/limit/LimitSwap.sol";
import { OraclePriceAdjuster } from "../../contracts/instructions/limit/OraclePriceAdjuster.sol";
import { PiecewiseLinearSurcharge } from "../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol";
import { StaticBalances } from "../../contracts/instructions/limit/StaticBalances.sol";
import { FeeProtocol } from "../../contracts/instructions/mixin/FeeProtocol.sol";
import { FeeProtocolSurplus } from "../../contracts/instructions/mixin/FeeProtocolSurplus.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";

import { Time } from "../../contracts/libs/Time.sol";
import { MakerTraitsLib } from "../../contracts/libs/traits/MakerTraits.sol";

import { Strategies } from "../../contracts/strategies/Strategies.sol";

import { DeployCode, SwapVMRouter, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";

import { PriceOracleMock } from "./mocks/PriceOracleMock.sol";

import { dynamic } from "./utils/Dynamic.sol";

/**
 * @title StrategiesFusion
 * @notice Tests for the Fusion settlement shaped order builder
 */
contract StrategiesFusionTest is Test {
    SwapVMRouter public swapVM;
    TraitsHelper internal orders;
    TokenMock public tokenA;
    TokenMock public tokenB;
    TokenMock public kyc;
    PriceOracleMock public oracle;

    uint256 public makerPK = 0x1234;
    address public maker = vm.addr(0x1234);
    address public resolver1 = makeAddr("resolver1");
    address public resolver2 = makeAddr("resolver2");
    address public alien = makeAddr("alien");
    address public stranger = makeAddr("stranger");
    address public integrator = makeAddr("integrator");
    address public protocol = makeAddr("protocol");

    uint40 constant START = 1_700_000_000;
    uint128 constant BALANCE_IN = 100e18;
    uint128 constant BALANCE_OUT = 200e18;
    uint128 constant ESTIMATED_IN = 120e18;
    // Token out priced at 0.5 token in by the oracle, so the market values `BALANCE_OUT` at `BALANCE_IN`
    int256 constant ORACLE_PRICE = 0.5e18;
    uint160 constant MARKET_VALUE = uint160(BALANCE_IN);
    uint24 constant MAX_STALENESS = 1 hours;

    FeeProtocol.ProviderConfig[] internal noProviders;

    function setUp() public {
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.SwapVMRouter(address(0), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token A", "TKA");
        tokenB = new TokenMock("Token B", "TKB");
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);
        kyc = new TokenMock("Access token", "KYC");
        oracle = new PriceOracleMock(ORACLE_PRICE, START - 1000);

        tokenB.mint(maker, 1e30);
        vm.prank(maker);
        tokenB.approve(address(swapVM), type(uint256).max);

        kyc.mint(alien, 1);
        vm.fee(0);
    }

    // Shape tests

    function test_StrategiesFusion_FullLayout() public view {
        Strategies.FusionOrder memory args = _fullArgs();
        bytes memory program = this.fusionOrder(_prefix(), args);

        bytes memory head = bytes.concat(
            Deadline.build(START + 1000),
            Salt.build(uint64(42)),
            StaticBalances.build(BALANCE_IN, BALANCE_OUT)
        );
        bytes memory whitelist = Whitelist.build(0, args.whitelistResolvers);
        bytes memory gate = OnlyTakerTokenBalanceNonZero.build(address(kyc));
        bytes memory publicFees = FeeProtocol.build(true, args.feeReceivers, noProviders);
        bytes memory whitelistedFees = FeeProtocol.build(true, _receivers(0.0025e7, 0.01e7, 0.1e7), noProviders);

        uint16 whitelistedPC = uint16(head.length + whitelist.length + gate.length + publicFees.length + Jump.sizeOf());
        uint16 commonPC = whitelistedPC + uint16(whitelistedFees.length);

        assertEq(program, bytes.concat(
            head,
            Whitelist.build(whitelistedPC, args.whitelistResolvers),
            gate,
            publicFees,
            Jump.build(commonPC),
            whitelistedFees,
            FeeProtocolSurplus.build(true, ESTIMATED_IN),
            PiecewiseLinearSurcharge.build(true, START, args.auctionDurations, args.auctionScales),
            OraclePriceAdjuster.build(true, MARKET_VALUE, 18, 18, args.oracleFeeds),
            BaseFeeAdjuster.build(true, 0, 3000e18, 150_000),
            InvalidateTokenOut.build(),
            LimitSwap.build(true)
        ));
    }

    function test_StrategiesFusion_BuyFillGridLayout() public view {
        Strategies.FusionOrder memory args = _fullArgs();
        args.sell = false;
        _setFillGrid(args);

        bytes memory program = this.fusionOrder(new bytes[](0), args);

        bytes memory head = StaticBalances.build(BALANCE_IN, BALANCE_OUT);
        bytes memory whitelist = Whitelist.build(0, args.whitelistResolvers);
        bytes memory gate = OnlyTakerTokenBalanceNonZero.build(address(kyc));
        bytes memory publicFees = FeeProtocol.build(false, args.feeReceivers, noProviders);
        bytes memory whitelistedFees = FeeProtocol.build(false, _receivers(0.0025e7, 0.01e7, 0.1e7), noProviders);

        uint16 whitelistedPC = uint16(head.length + whitelist.length + gate.length + publicFees.length + Jump.sizeOf());
        uint16 commonPC = whitelistedPC + uint16(whitelistedFees.length);

        assertEq(program, bytes.concat(
            head,
            Whitelist.build(whitelistedPC, args.whitelistResolvers),
            gate,
            publicFees,
            Jump.build(commonPC),
            whitelistedFees,
            FeeProtocolSurplus.build(false, ESTIMATED_IN),
            PiecewiseLinearSurcharge.build(false, START, args.auctionDurations, args.auctionScales),
            OraclePriceAdjuster.build(false, MARKET_VALUE, 18, 18, args.oracleFeeds),
            BaseFeeAdjuster.build(false, 0, 3000e18, 150_000),
            InvalidateTokenIn.build(),
            FillGridAdjuster.build(false, args.fillBps, args.adjustBps),
            LimitSwap.build(true)
        ));
    }

    function test_StrategiesFusion_WhitelistOnlyLayout() public view {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.whitelistResolvers = dynamic([resolver1, resolver2]);

        bytes memory head = StaticBalances.build(BALANCE_IN, BALANCE_OUT);
        bytes memory whitelist = Whitelist.build(0, args.whitelistResolvers);

        // Nothing on either branch: whitelisted resolvers jump over the public jump, which jumps over nothing
        uint16 whitelistedPC = uint16(head.length + whitelist.length + Jump.sizeOf());

        assertEq(this.fusionOrder(new bytes[](0), args), bytes.concat(
            head,
            Whitelist.build(whitelistedPC, args.whitelistResolvers),
            Jump.build(whitelistedPC),
            InvalidateTokenOut.build(),
            LimitSwap.build(true)
        ));
    }

    function test_StrategiesFusion_MinimalLayout() public view {
        Strategies.FusionOrder memory args = _minimalArgs();

        assertEq(this.fusionOrder(new bytes[](0), args), bytes.concat(
            StaticBalances.build(BALANCE_IN, BALANCE_OUT),
            InvalidateTokenOut.build(),
            LimitSwap.build(true)
        ));
    }

    function test_StrategiesFusion_FillOrKillLayout() public view {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.allowPartialFills = false;
        args.allowMultipleFills = false;
        args.nonce = 7;
        _setAuction(args);

        assertEq(this.fusionOrder(new bytes[](0), args), bytes.concat(
            StaticBalances.build(BALANCE_IN, BALANCE_OUT),
            PiecewiseLinearSurcharge.build(true, START, args.auctionDurations, args.auctionScales),
            InvalidateBit.build(7),
            LimitSwapFullAmount.build(true)
        ));
    }

    function test_StrategiesFusion_SinglePartialFillLayout() public view {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.allowMultipleFills = false;
        args.nonce = 7;

        assertEq(this.fusionOrder(new bytes[](0), args), bytes.concat(
            StaticBalances.build(BALANCE_IN, BALANCE_OUT),
            InvalidateBit.build(7),
            LimitSwap.build(true)
        ));
    }

    // Validation tests

    function test_StrategiesFusion_RevertWhitelistDiscountWithoutWhitelist() public {
        Strategies.FusionOrder memory args = _fullArgs();
        args.whitelistResolvers = new address[](0);

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(_prefix(), args);
    }

    function test_StrategiesFusion_RevertWhitelistDiscountAboveFull() public {
        Strategies.FusionOrder memory args = _fullArgs();
        args.whitelistFeeDiscount = 1e7 + 1;

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(_prefix(), args);
    }

    function test_StrategiesFusion_RevertBuySurplusEstimationAboveBalanceOut() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.sell = false;
        args.feeReceivers = _receivers(0, 0.02e7, 0.1e7);
        args.surplusEstimation = BALANCE_OUT + 1;

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertOracleMarketValueWithoutFeeds() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.oracleMarketValue = MARKET_VALUE;

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertGasBumpWithoutAuction() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setGasBump(args);

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertSurplusEstimationBelowBalanceIn() public {
        Strategies.FusionOrder memory args = _fullArgs();
        args.surplusEstimation = BALANCE_IN - 1;

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(_prefix(), args);
    }

    function test_StrategiesFusion_RevertSurplusEstimationBelowBalanceInReverse() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.direction = false;
        args.feeReceivers = _receivers(0, 0.02e7, 0.1e7);
        // Above balance A, below balance B, which is the input side now
        args.surplusEstimation = 150e18;

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertWhitelistTargetOverflow() public {
        // 5500 private-order prefixes of 12 bytes push the whitelist target past uint16
        bytes[] memory prefix = new bytes[](5500);
        for (uint256 i; i < prefix.length; i++) prefix[i] = PrivateOrder.build(resolver1);

        Strategies.FusionOrder memory args = _minimalArgs();
        args.whitelistResolvers = dynamic([resolver1]);

        vm.expectPartialRevert(SafeCast.SafeCastOverflowedUintDowncast.selector);
        this.fusionOrder(prefix, args);
    }

    function test_StrategiesFusion_RevertFillGridWithoutPartialFills() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.allowPartialFills = false;
        _setAuction(args);
        _setFillGrid(args);

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertFillGridWithoutAuction() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setFillGrid(args);

        vm.expectRevert(Strategies.OrderInconsistent.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    function test_StrategiesFusion_RevertFillGridLengthMismatch() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);
        args.fillBps = dynamic([uint24(0)]);

        vm.expectRevert(FillGridAdjuster.FillGridAdjusterMismatchInputLengths.selector);
        this.fusionOrder(new bytes[](0), args);
    }

    // Execution tests

    function test_StrategiesFusion_WhitelistGateAndFees() public {
        ISwapVM.Order memory order = _order(this.fusionOrder(_prefix(), _fullArgs()));
        bytes memory exactInData = _takerData(order);

        // Public path requires the access token; resolvers skip it immediately
        vm.warp(START);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(OnlyTakerTokenBalanceNonZero.TakerTokenBalanceIsZero.selector, address(kyc)));
        swapVM.quote(order, 1e18, exactInData);

        // Auction start: +50% surcharge, 148.125e18 net in plus the halved 1.25% flat fee on top
        tokenA.mint(resolver1, 150e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 149.9765625e18, exactInData);
        vm.stopPrank();

        assertEq(amountIn, 149.9765625e18);
        assertEq(amountOut, 197.5e18, "148.125e18 net in at 150e18 per 200e18");
        assertEq(tokenB.balanceOf(resolver1), 197.5e18);
        // Flat 1.48125e18 plus 10% of the 29.625e18 surplus over the 118.5e18 pro-rata estimate
        assertEq(tokenA.balanceOf(protocol), 4.44375e18, "Whitelisted protocol fee");
        assertEq(tokenA.balanceOf(integrator), 0.3703125e18, "Half the 0.5% integrator fee");
        assertEq(tokenA.balanceOf(maker), 145.1625e18, "Maker receives input minus fees");
        assertEq(swapVM.tokenOutInvalidators(maker, swapVM.hash(order), address(tokenB)), 197.5e18);

        // Public pays full fees while every listed resolver receives the discount
        vm.prank(alien);
        (, uint256 alienOut,) = swapVM.quote(order, 1e18, exactInData);
        vm.prank(resolver2);
        (, uint256 resolverOut,) = swapVM.quote(order, 1e18, exactInData);
        assertGt(alienOut, 0);
        assertGt(resolverOut, alienOut, "Whitelisted resolvers pay lower fees");
    }

    function test_StrategiesFusion_AuctionDecaysToBalanceIn() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        (, uint256 startOut,) = swapVM.quote(order, 1e18, exactInData);
        vm.warp(START + 50);
        (, uint256 middleOut,) = swapVM.quote(order, 1e18, exactInData);
        vm.warp(START + 100);
        (, uint256 endOut,) = swapVM.quote(order, 1e18, exactInData);

        assertEq(startOut, 1e18 * BALANCE_OUT / (BALANCE_IN * 3 / 2), "+50% at start");
        assertGt(middleOut, startOut);
        assertGt(endOut, middleOut);
        assertEq(endOut, 1e18 * BALANCE_OUT / BALANCE_IN, "Order rate at the end");
    }

    function test_StrategiesFusion_OracleShiftsPrice() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);
        _setOracle(args);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        // Auction start: +50% surcharge, 150e18 in for 200e18 out while the oracle sits at the market value
        vm.warp(START);
        (, uint256 amountOut,) = swapVM.quote(order, 15e18, exactInData);
        assertEq(amountOut, 20e18, "Oracle at market changes nothing");

        // Market up 20%: the maker asks 20e18 more on top of the auction surcharge
        oracle.setRoundData(ORACLE_PRICE * 6 / 5, START);
        (, amountOut,) = swapVM.quote(order, 17e18, exactInData);
        assertEq(amountOut, 20e18, "Rise adds to the receive");

        // Market down 20%: the drop consumes the surcharge, 130e18 in for 200e18 out
        oracle.setRoundData(ORACLE_PRICE * 4 / 5, START);
        (, amountOut,) = swapVM.quote(order, 13e18, exactInData);
        assertEq(amountOut, 20e18, "Fall consumes the surcharge");

        // Auction over: no surcharge left to consume, the limit price holds
        vm.warp(START + 100);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18, "Limit price holds");

        // Stale feed reverts
        vm.warp(START + MAX_STALENESS + 1);
        vm.expectRevert(abi.encodeWithSelector(
            OraclePriceAdjuster.OraclePriceAdjusterOraclePriceStale.selector, START + MAX_STALENESS + 1, START, MAX_STALENESS
        ));
        swapVM.quote(order, 10e18, exactInData);
    }

    function test_StrategiesFusion_BuyMultipleFillsBoundInput() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.sell = false;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        tokenA.mint(resolver1, 1e30);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 75e18, exactInData);
        assertEq(amountIn, 75e18);
        assertEq(amountOut, 150e18);

        (amountIn, amountOut,) = swapVM.swap(order, 50e18, exactInData);
        assertEq(amountIn, 25e18, "Clamped to the remaining maker buy amount");
        assertEq(amountOut, 50e18);
        vm.stopPrank();

        assertEq(swapVM.tokenInInvalidators(maker, swapVM.hash(order), address(tokenA)), BALANCE_IN);
        assertEq(tokenA.balanceOf(maker), BALANCE_IN);
        assertEq(tokenB.balanceOf(resolver1), BALANCE_OUT);
    }

    function test_StrategiesFusion_BuyFeesAndSurplusPaidInTokenOut() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.sell = false;
        _setAuction(args);
        args.feeReceivers = _receivers(0, 0.1e7, 0.2e7);
        args.surplusEstimation = BALANCE_OUT;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        tokenA.mint(resolver1, 50e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 50e18, exactInData);
        vm.stopPrank();

        // +50% maker-price improvement: 50e18 in has 66.66e18 gross out.
        // The taker receives gross / 1.1 (10% of net on top); protocol also receives 20% of the 33.33e18 saved vs estimation.
        uint256 expectedOut = 60_606_060_606_060_606_061;
        uint256 expectedFee = 12_727_272_727_272_727_272;
        assertEq(amountIn, 50e18);
        assertEq(amountOut, expectedOut);
        assertEq(tokenA.balanceOf(maker), 50e18);
        assertEq(tokenB.balanceOf(resolver1), expectedOut);
        assertEq(tokenB.balanceOf(protocol), expectedFee);
        assertEq(tokenB.balanceOf(maker), 1e30 - expectedOut - expectedFee);
    }

    function test_StrategiesFusion_BuyAuctionOracleAndGasAdjustSpend() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.sell = false;
        _setAuction(args);
        _setOracle(args);
        args.oracleMarketValue = uint160(BALANCE_OUT);
        _setGasBump(args);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        (, uint256 amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 13_333_333_333_333_333_333, "Auction improves maker buy price by 50%");

        oracle.setRoundData(ORACLE_PRICE * 6 / 5, START);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 10e18, "Token out appreciation further reduces maker spend");

        oracle.setRoundData(ORACLE_PRICE, START);
        vm.fee(10 gwei);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 13_783_333_333_333_333_333, "Gas cost increases maker spend within surcharge");
    }

    function test_StrategiesFusion_BuyFillGridImprovesEarlyFillPrice() public {
        Strategies.FusionOrder memory plainArgs = _minimalArgs();
        plainArgs.sell = false;
        _setAuction(plainArgs);

        Strategies.FusionOrder memory gridArgs = _minimalArgs();
        gridArgs.sell = false;
        _setAuction(gridArgs);
        _setFillGrid(gridArgs);

        ISwapVM.Order memory plainOrder = _order(this.fusionOrder(new bytes[](0), plainArgs));
        ISwapVM.Order memory gridOrder = _order(this.fusionOrder(new bytes[](0), gridArgs));

        vm.warp(START);
        (, uint256 plainPartialOut,) = swapVM.quote(plainOrder, 10e18, _takerData(plainOrder));
        (, uint256 gridPartialOut,) = swapVM.quote(gridOrder, 10e18, _takerData(gridOrder));
        assertLt(gridPartialOut, plainPartialOut, "Fill grid improves the maker price for an early partial fill");

        (, uint256 plainFullOut,) = swapVM.quote(plainOrder, BALANCE_IN, _takerData(plainOrder));
        (, uint256 gridFullOut,) = swapVM.quote(gridOrder, BALANCE_IN, _takerData(gridOrder));
        assertEq(gridFullOut, plainFullOut, "Fill grid converges to the auction price at full fill");
        assertEq(gridFullOut, 133_333_333_333_333_333_334);
    }

    function test_StrategiesFusion_FillOrKillExecution() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.allowPartialFills = false;
        args.allowMultipleFills = false;
        args.nonce = 7;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        tokenA.mint(resolver1, 1e30);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);

        vm.expectRevert(abi.encodeWithSelector(LimitSwapFullAmount.LimitSwapAmountShouldCoverBalance.selector, 50e18, BALANCE_IN));
        swapVM.swap(order, 50e18, exactInData);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, BALANCE_IN, exactInData);
        assertEq(amountIn, BALANCE_IN);
        assertEq(amountOut, BALANCE_OUT);

        vm.expectRevert(abi.encodeWithSelector(InvalidateBit.InvalidateBitAlreadySet.selector, maker, 7, 1 << 7));
        swapVM.swap(order, BALANCE_IN, exactInData);
        vm.stopPrank();
    }

    function test_StrategiesFusion_GasBumpDiscountsWithinSurcharge() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);
        _setGasBump(args);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        // 10 gwei * 150k gas at 3000 token in per ETH = 4.5e18 off the 150e18 auction start
        vm.warp(START);
        vm.fee(10 gwei);
        (, uint256 amountOut,) = swapVM.quote(order, 14.55e18, exactInData);
        assertEq(amountOut, 20e18, "Gas cost taken off the surcharge");

        // 450e18 worth of gas is capped at the 50e18 surcharge, the limit price holds
        vm.fee(1000 gwei);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18, "Discount capped at the surcharge");

        // Auction over: nothing left to discount
        vm.warp(START + 100);
        vm.fee(10 gwei);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18, "No discount below the limit price");
    }

    function test_StrategiesFusion_MultipleFillsShareTheBalances() public {
        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), _minimalArgs()));
        bytes memory exactInData = _takerData(order);

        tokenA.mint(resolver1, 1e30);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 75e18, exactInData);
        assertEq(amountIn, 75e18);
        assertEq(amountOut, 150e18);

        // Only 50e18 out remain, the fill is clamped to what buys them
        (amountIn, amountOut,) = swapVM.swap(order, 50e18, exactInData);
        assertEq(amountIn, 25e18, "Clamped to the remaining balance in");
        assertEq(amountOut, 50e18, "Remaining balance out");

        assertEq(tokenA.balanceOf(maker), BALANCE_IN);
        assertEq(tokenB.balanceOf(resolver1), BALANCE_OUT);
        assertEq(swapVM.tokenOutInvalidators(maker, swapVM.hash(order), address(tokenB)), BALANCE_OUT);

        // Nothing left: the fill degenerates to zero and is rejected
        vm.expectRevert(MakerTraitsLib.MakerTraitsZeroAmountInNotAllowed.selector);
        swapVM.swap(order, 1e18, exactInData);
        vm.stopPrank();
    }

    function test_StrategiesFusion_SurplusFeeOnlyAboveEstimation() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);
        args.feeReceivers = _receivers(0, 0.02e7, 0.1e7);
        args.surplusEstimation = ESTIMATED_IN;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        // Auction over: 99.96e18 in nets 98e18 plus the 2% flat fee, below the 117.6e18 pro-rata estimate
        vm.warp(START + 100);
        tokenA.mint(resolver1, 100e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 99.96e18, exactInData);
        vm.stopPrank();

        assertEq(amountIn, 99.96e18);
        assertEq(amountOut, 196e18);
        assertEq(tokenA.balanceOf(protocol), 1.96e18, "Flat fee only");
        assertEq(tokenA.balanceOf(maker), 98e18);
    }

    function test_StrategiesFusion_OneDirectionOnly() public {
        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), _minimalArgs()));
        bytes memory bToAData = _takerData(order, false);

        vm.expectRevert(LimitSwap.LimitSwapDirectionMismatch.selector);
        swapVM.quote(order, 10e18, bToAData);
    }

    function test_StrategiesFusion_ReverseDirectionSellsTokenA() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.direction = false;
        args.balanceA = BALANCE_OUT;
        args.balanceB = BALANCE_IN;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory bToAData = _takerData(order, false);
        bytes memory aToBData = _takerData(order, true);

        (, uint256 amountOut,) = swapVM.quote(order, 10e18, bToAData);
        assertEq(amountOut, 20e18, "10 token B buys 20 token A");

        vm.expectRevert(LimitSwap.LimitSwapDirectionMismatch.selector);
        swapVM.quote(order, 10e18, aToBData);
    }

    function test_StrategiesFusion_AccessTokenGatesEveryoneWithoutWhitelist() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.accessToken = address(kyc);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.prank(resolver1);
        vm.expectRevert(abi.encodeWithSelector(OnlyTakerTokenBalanceNonZero.TakerTokenBalanceIsZero.selector, address(kyc)));
        swapVM.quote(order, 10e18, exactInData);

        vm.prank(alien);
        (, uint256 amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18, "Holder fills at the order rate");
    }

    function test_StrategiesFusion_SinglePartialFillBurnsTheNonce() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.allowMultipleFills = false;
        args.nonce = 3;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        tokenA.mint(resolver1, 1e30);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 50e18, exactInData);
        assertEq(amountIn, 50e18);
        assertEq(amountOut, 100e18, "Half the order at the order rate");

        vm.expectRevert(abi.encodeWithSelector(InvalidateBit.InvalidateBitAlreadySet.selector, maker, 3, 1 << 3));
        swapVM.swap(order, 50e18, exactInData);
        vm.stopPrank();
    }

    function test_StrategiesFusion_AuctionRelativeToAnnouncement() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setAuction(args);
        args.auctionStartTime = Time.RELATIVE_TIME_FLAG | 100;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(makerPK, swapVM.hash(order));
        swapVM.registerOrder(order, abi.encodePacked(r, s, v));

        // Announced at START, the auction runs START + 100 .. START + 200: half decayed at START + 150
        vm.warp(START + 150);
        (, uint256 amountOut,) = swapVM.quote(order, 12.5e18, exactInData);
        assertEq(amountOut, 20e18, "+25% halfway through the auction");

        vm.warp(START + 200);
        (, amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18, "Limit price at the end");
    }

    function test_StrategiesFusion_PrefixExpiresAndPinsTheOrder() public {
        bytes[] memory prefix = new bytes[](2);
        prefix[0] = Deadline.build(START + 1000);
        prefix[1] = PrivateOrder.build(resolver1);

        ISwapVM.Order memory order = _order(this.fusionOrder(prefix, _minimalArgs()));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        vm.prank(resolver1);
        (, uint256 amountOut,) = swapVM.quote(order, 10e18, exactInData);
        assertEq(amountOut, 20e18);

        vm.prank(resolver2);
        vm.expectRevert(PrivateOrder.PrivateOrderInvalidTaker.selector);
        swapVM.quote(order, 10e18, exactInData);

        vm.warp(START + 1001);
        vm.prank(resolver1);
        vm.expectRevert(abi.encodeWithSelector(Deadline.DeadlineReached.selector, START + 1000));
        swapVM.quote(order, 10e18, exactInData);
    }

    function test_StrategiesFusion_WhitelistedResolversPayNothing() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.whitelistResolvers = dynamic([resolver1]);
        args.feeReceivers = _receivers(0, 0.02e7, 0);
        args.whitelistFeeDiscount = 1e7;

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        tokenA.mint(resolver1, 50e18);
        tokenA.mint(alien, 50e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (, uint256 resolverOut,) = swapVM.swap(order, 50e18, exactInData);
        vm.stopPrank();
        vm.startPrank(alien);
        tokenA.approve(address(swapVM), type(uint256).max);
        (, uint256 alienOut,) = swapVM.swap(order, 49.98e18, exactInData);
        vm.stopPrank();

        assertEq(resolverOut, 100e18, "Whole 50e18 at the order rate");
        assertEq(alienOut, 98e18, "49e18 net plus 2% on top");
        assertEq(tokenA.balanceOf(protocol), 0.98e18, "Fee from the public fill only");
        assertEq(tokenA.balanceOf(maker), 99e18);
    }

    function test_StrategiesFusion_ExactOutFillPaysFeeOnTop() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.feeReceivers = _receivers(0, 0.2e7, 0);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactOutData = _takerData(order, true, false);

        tokenA.mint(resolver1, 100e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 100e18, exactOutData);
        vm.stopPrank();

        assertEq(amountOut, 100e18, "Requested output");
        assertEq(amountIn, 60e18, "50e18 for the maker plus 20% fee on top");
        assertEq(tokenA.balanceOf(maker), 50e18);
        assertEq(tokenA.balanceOf(protocol), 10e18);
    }

    /// @dev Maker sells 1e18 for 2000e18 with 1% and 2% fees: each receiver takes its percent of the maker
    ///   amount independently, the taker pays 2060e18 for the full fill in both swap modes
    function test_StrategiesFusion_FeesArePercentsOfMakerAmount() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        args.balanceA = 2000e18;
        args.balanceB = 1e18;
        args.feeReceivers = _receivers(0.01e7, 0.02e7, 0);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));

        (uint256 quotedIn,,) = swapVM.quote(order, 1e18, _takerData(order, true, false));
        assertEq(quotedIn, 2060e18, "ExactOut: 2000e18 for the maker plus 20e18 and 40e18 on top");

        tokenA.mint(resolver1, 2060e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, 2060e18, _takerData(order));
        vm.stopPrank();

        assertEq(amountIn, 2060e18);
        assertEq(amountOut, 1e18, "Full fill");
        assertEq(tokenA.balanceOf(maker), 2000e18);
        assertEq(tokenA.balanceOf(integrator), 20e18, "1% of the maker amount");
        assertEq(tokenA.balanceOf(protocol), 40e18, "2% of the maker amount");
    }

    function test_StrategiesFusion_OracleShiftSharedAcrossFills() public {
        Strategies.FusionOrder memory args = _minimalArgs();
        _setOracle(args);
        oracle.setRoundData(ORACLE_PRICE * 6 / 5, START);

        ISwapVM.Order memory order = _order(this.fusionOrder(new bytes[](0), args));
        bytes memory exactInData = _takerData(order);

        vm.warp(START);
        tokenA.mint(resolver1, 120e18);
        vm.startPrank(resolver1);
        tokenA.approve(address(swapVM), type(uint256).max);
        (, uint256 firstOut,) = swapVM.swap(order, 60e18, exactInData);
        (, uint256 secondOut,) = swapVM.swap(order, 60e18, exactInData);
        vm.stopPrank();

        assertEq(firstOut, 100e18, "Market up 20%: 120e18 buys the whole order");
        assertEq(secondOut, 100e18, "Same rate for the remaining half");
        assertEq(tokenA.balanceOf(maker), 120e18);
    }

    // Fixtures

    function _prefix() internal pure returns (bytes[] memory prefix) {
        prefix = new bytes[](2);
        prefix[0] = Deadline.build(START + 1000);
        prefix[1] = Salt.build(uint64(42));
    }

    function _setAuction(Strategies.FusionOrder memory args) internal pure {
        args.auctionStartTime = START;
        args.auctionDurations = dynamic([uint16(100)]);
        args.auctionScales = dynamic([uint24(1 << 22), 0]);
    }

    function _setFillGrid(Strategies.FusionOrder memory args) internal pure {
        args.fillBps = dynamic([uint24(0), 0.2e7, 0.4e7, 0.7e7]);
        args.adjustBps = dynamic([uint24(0.1e7), 0.08e7, 0.05e7, 0.04e7]);
    }

    function _setGasBump(Strategies.FusionOrder memory args) internal pure {
        args.baseGasPrice = 0;
        args.ethPrice = 3000e18;
        args.gasAmount = 150_000;
    }

    function _setOracle(Strategies.FusionOrder memory args) internal view {
        args.oracleMarketValue = MARKET_VALUE;
        args.tokenInDecimals = 18;
        args.tokenOutDecimals = 18;
        args.oracleFeeds = new OraclePriceAdjuster.Feed[](1);
        args.oracleFeeds[0] = OraclePriceAdjuster.Feed({
            oracleDecimals: 18,
            isDenominator: false,
            maxStaleness: MAX_STALENESS,
            oracle: address(oracle)
        });
    }

    function _receivers(
        uint24 integratorBps,
        uint24 protocolBps,
        uint24 surplusBps
    ) internal view returns (FeeProtocol.ReceiverConfig[] memory receivers) {
        receivers = new FeeProtocol.ReceiverConfig[](integratorBps > 0 ? 2 : 1);
        receivers[0] = FeeProtocol.ReceiverConfig({ receiver: protocol, feeBps: protocolBps, surplusBps: surplusBps });
        if (integratorBps > 0) {
            receivers[1] = FeeProtocol.ReceiverConfig({ receiver: integrator, feeBps: integratorBps, surplusBps: 0 });
        }
    }

    function _minimalArgs() internal pure returns (Strategies.FusionOrder memory) {
        return Strategies.FusionOrder({
            balanceA: BALANCE_IN,
            balanceB: BALANCE_OUT,
            direction: true,
            sell: true,
            allowPartialFills: true,
            allowMultipleFills: true,
            nonce: 0,
            auctionStartTime: 0,
            auctionDurations: new uint16[](0),
            auctionScales: new uint24[](0),
            fillBps: new uint24[](0),
            adjustBps: new uint24[](0),
            oracleMarketValue: 0,
            tokenInDecimals: 0,
            tokenOutDecimals: 0,
            oracleFeeds: new OraclePriceAdjuster.Feed[](0),
            baseGasPrice: 0,
            ethPrice: 0,
            gasAmount: 0,
            whitelistResolvers: new address[](0),
            accessToken: address(0),
            feeReceivers: new FeeProtocol.ReceiverConfig[](0),
            whitelistFeeDiscount: 0,
            surplusEstimation: 0
        });
    }

    /// @dev Two coequal resolvers skip the access-token gate and receive discounted fees.
    ///   Public takers pay 0.5% to the integrator and 2% + 10% surplus to the protocol,
    ///   whitelisted resolvers pay half the flat fees and the same surplus
    ///   The oracle sits at the market value the order was priced at, so it shifts nothing
    function _fullArgs() internal view returns (Strategies.FusionOrder memory args) {
        args = _minimalArgs();
        _setAuction(args);
        _setOracle(args);
        _setGasBump(args);
        args.whitelistResolvers = dynamic([resolver1, resolver2]);
        args.accessToken = address(kyc);
        args.feeReceivers = _receivers(0.005e7, 0.02e7, 0.1e7);
        args.whitelistFeeDiscount = 0.5e7;
        args.surplusEstimation = ESTIMATED_IN;
    }

    function _order(bytes memory program) internal view returns (ISwapVM.Order memory) {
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

    function _takerData(ISwapVM.Order memory order) internal view returns (bytes memory) {
        return _takerData(order, true);
    }

    function _takerData(ISwapVM.Order memory order, bool isAToB) internal view returns (bytes memory) {
        return _takerData(order, isAToB, true);
    }

    function _takerData(ISwapVM.Order memory order, bool isAToB, bool isExactIn) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(makerPK, swapVM.hash(order));

        return orders.TakerTraitsLibBuild(TraitsHelper.TakerTraitsLibArgs({
            taker: address(0),
            isExactIn: isExactIn,
            shouldUnwrapWeth: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: isAToB,
            allowPartialFill: true,
            usePermit2: false,
            threshold: "",
            to: address(0),
            hasPreTransferInCallback: false,
            signature: abi.encodePacked(r, s, v)
        }));
    }

    // External routing memory test data into the calldata-only builder

    function fusionOrder(bytes[] calldata prefix, Strategies.FusionOrder calldata args) external pure returns (bytes memory) {
        return Strategies.buildFusionOrder(prefix, args);
    }
}
