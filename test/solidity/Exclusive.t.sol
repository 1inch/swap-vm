// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Test } from "forge-std/Test.sol";
import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";
import { LimitSwapVMRouter, DeployCode, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";
import { TakerTraitsLib } from "../../contracts/libs/traits/TakerTraits.sol";
import { StaticBalances } from "../../contracts/instructions/limit/StaticBalances.sol";
import { FeeProtocol } from "../../contracts/instructions/mixin/FeeProtocol.sol";
import { FeeProtocolSurplus } from "../../contracts/instructions/mixin/FeeProtocolSurplus.sol";
import { Whitelist } from "../../contracts/instructions/common/Whitelist.sol";
import { OnlyTakerTokenBalanceNonZero } from "../../contracts/instructions/common/TokenValidators.sol";
import { InvalidateTokenIn, InvalidateTokenOut } from "../../contracts/instructions/limit/InvalidateToken.sol";
import { Exclusive } from "../../contracts/instructions/limit/Exclusive.sol";
import { RequireMinRate } from "../../contracts/instructions/common/RequireMinRate.sol";
import { PiecewiseLinearSurcharge } from "../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol";
import { LimitSwap } from "../../contracts/instructions/limit/LimitSwap.sol";
import { Jump } from "../../contracts/instructions/common/Jumps.sol";

/// @title Exclusive tests
/// @dev Maker gives tokenB for tokenA, the limit rate is BALANCE_A : BALANCE_B
contract ExclusiveTest is Test {
    struct Quote {
        uint40 fillDeadline;
        uint64 nonce;
        uint256 amountIn;
        uint256 amountOut;
        uint256 takerAmount;
    }

    uint256 constant BALANCE_A = 100e18;
    uint256 constant BALANCE_B = 200e18;
    uint16 constant AUCTION_DURATION = 180;
    uint24 constant AUCTION_START_SCALE = 1 << 21; // +25% to the limit rate, 1 << 23 is 100%
    uint24 constant FEE_GOOD_BPS = 10_000; // 0.1% (1e7 = 100%)
    uint24 constant FEE_BAD_BPS = 50_000; // 0.5%
    uint24 constant SURPLUS_BPS = 500_000; // 5%

    LimitSwapVMRouter public swapVM;
    TraitsHelper internal orders;
    TokenMock public tokenA;
    TokenMock public tokenB;
    TokenMock public accessToken;

    uint256 public makerPK = 0x1234;
    uint256 public authorityPK = 0x5678;
    address public maker;
    address public authority;
    address public taker;
    address public whitelistedTaker = address(0x1111);
    address public feeReceiver = address(0xFEE);
    uint40 public exclusivityDeadline;

    function setUp() public {
        maker = vm.addr(makerPK);
        authority = vm.addr(authorityPK);
        taker = address(this);
        exclusivityDeadline = uint40(block.timestamp + 30);
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.LimitSwapVMRouter(address(0), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token A", "TKA");
        tokenB = new TokenMock("Token B", "TKB");
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);
        accessToken = new TokenMock("Access", "ACC");

        tokenA.mint(taker, 10000e18);
        tokenA.approve(address(swapVM), type(uint256).max);
        accessToken.mint(taker, 1);

        tokenA.mint(whitelistedTaker, 10000e18);
        vm.prank(whitelistedTaker);
        tokenA.approve(address(swapVM), type(uint256).max);

        tokenB.mint(maker, 10000e18);
        vm.prank(maker);
        tokenB.approve(address(swapVM), type(uint256).max);
    }

    /// @dev Builds the order with following scheme:
    /// StaticBalances -> FeeProtocolSurplus -> Whitelist(GOOD)
    ///   /* false */ feeProtocolBad  -> Exclusive(EXCL) -> OnlyTakerTokenBalanceNonZero -> Jump(AUCT)
    /// GOOD:
    ///   /* true  */ feeProtocolGood -> Exclusive(EXCL)
    /// AUCT:
    ///   PiecewiseLinearSurcharge -> RequireMinRate -> InvalidateToken -> LimitSwap -> Jump(0xffff)
    /// EXCL:
    ///   RequireMinRate -> InvalidateToken
    function _createOrder(bool sell) internal view returns (ISwapVM.Order memory) {
        address[] memory allowed = new address[](1);
        allowed[0] = whitelistedTaker;

        bytes memory prefix = bytes.concat(
            StaticBalances.build(BALANCE_A, BALANCE_B),
            FeeProtocolSurplus.build(sell, uint128(sell ? BALANCE_A : BALANCE_B))
        );
        bytes memory feeBad = _feeProtocol(sell, FEE_BAD_BPS, SURPLUS_BPS);
        bytes memory feeGood = _feeProtocol(sell, FEE_GOOD_BPS, SURPLUS_BPS);
        bytes memory accessCheck = OnlyTakerTokenBalanceNonZero.build(address(accessToken));
        bytes memory invalidate = sell ? InvalidateTokenOut.build() : InvalidateTokenIn.build();
        bytes memory minRate = RequireMinRate.build(1e18, 2e18);
        bytes memory auction = bytes.concat(
            _auction(sell),
            minRate,
            invalidate,
            LimitSwap.build(address(tokenA), address(tokenB)),
            Jump.build(type(uint16).max)
        );

        uint16 goodPC = uint16(
            prefix.length + Whitelist.sizeOf(allowed.length)
                + feeBad.length + Exclusive.sizeOf() + accessCheck.length + Jump.sizeOf()
        );
        uint16 auctPC = uint16(goodPC + feeGood.length + Exclusive.sizeOf());
        uint16 exclPC = uint16(auctPC + auction.length);

        bytes memory program = bytes.concat(
            prefix,
            Whitelist.build(goodPC, allowed),
            feeBad,
            Exclusive.build(exclPC, sell, address(tokenA), address(tokenB), exclusivityDeadline, authority),
            accessCheck,
            Jump.build(auctPC),
            feeGood,
            Exclusive.build(exclPC, sell, address(tokenA), address(tokenB), exclusivityDeadline, authority),
            auction,
            minRate,
            invalidate
        );

        return orders.MakerTraitsLibBuild(TraitsHelper.MakerTraitsLibArgs({
            maker: maker,
            receiver: address(0),
            tokenA: address(tokenA),
            tokenB: address(tokenB),
            shouldUnwrapWeth: false,
            useAquaInsteadOfSignature: false,
            usePermit2: false,
            allowZeroAmountIn: false,
            program: program
        }));
    }

    function _feeProtocol(bool isTokenIn, uint24 feeBps, uint24 surplusBps) internal view returns (bytes memory) {
        FeeProtocol.ReceiverConfig[] memory receivers = new FeeProtocol.ReceiverConfig[](1);
        receivers[0] = FeeProtocol.ReceiverConfig({
            receiver: feeReceiver,
            feeBps: feeBps,
            surplusBps: surplusBps
        });
        FeeProtocol.ProviderConfig[] memory providers = new FeeProtocol.ProviderConfig[](0);
        return FeeProtocol.build(isTokenIn, receivers, providers);
    }

    /// @dev Dutch auction from AUCTION_START_SCALE at the end of the exclusivity window to the limit rate, which stays after the auction
    function _auction(bool sell) internal view returns (bytes memory) {
        uint16[] memory durations = new uint16[](1);
        uint24[] memory scales = new uint24[](2);
        durations[0] = AUCTION_DURATION;
        scales[0] = AUCTION_START_SCALE;

        return PiecewiseLinearSurcharge.build(sell, exclusivityDeadline, durations, scales);
    }

    /// @dev TraitsHelper does not pass `instructionsArgs`, so the taker data is built by the library
    function _takerData(
        ISwapVM.Order memory order, bool isExactIn, bytes memory instructionsArgs
    ) internal view returns (bytes memory) {
        (bytes32 r, bytes32 vs) = vm.signCompact(makerPK, swapVM.hash(order));
        TakerTraitsLib.Args memory args;
        args.isExactIn = isExactIn;
        args.isAToB = true;
        args.instructionsArgs = instructionsArgs;
        args.signature = abi.encodePacked(r, vs);
        return TakerTraitsLib.build(args);
    }
}
