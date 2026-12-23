// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Test } from "forge-std/Test.sol";
import { ECDSA } from "@1inch/solidity-utils/contracts/libraries/ECDSA.sol";
import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";
import { IERC1271 } from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import { IERC5267 } from "@openzeppelin/contracts/interfaces/IERC5267.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";
import { LimitSwapVMRouter, DeployCode, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";
import { TakerTraitsLib } from "../../contracts/libs/traits/TakerTraits.sol";
import { ContextLib } from "../../contracts/libs/vm/VM.sol";
import { StaticBalances } from "../../contracts/instructions/limit/StaticBalances.sol";
import { FeeProtocol } from "../../contracts/instructions/mixin/FeeProtocol.sol";
import { FeeProtocolSurplus } from "../../contracts/instructions/mixin/FeeProtocolSurplus.sol";
import { Whitelist } from "../../contracts/instructions/common/Whitelist.sol";
import { OnlyTakerTokenBalanceNonZero } from "../../contracts/instructions/common/TokenValidators.sol";
import { InvalidateTokenIn, InvalidateTokenOut } from "../../contracts/instructions/limit/InvalidateToken.sol";
import { Exclusive } from "../../contracts/instructions/limit/Exclusive.sol";
import { SimpleSettle } from "../../contracts/instructions/settle/SimpleSettle.sol";
import { RequireMinRate } from "../../contracts/instructions/common/RequireMinRate.sol";
import { PiecewiseLinearSurcharge } from "../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol";
import { LimitSwap } from "../../contracts/instructions/limit/LimitSwap.sol";
import { Jump } from "../../contracts/instructions/common/Jumps.sol";

contract MockERC1271Authority is IERC1271 {
    address public immutable OWNER;

    constructor(address owner_) {
        OWNER = owner_;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        return ECDSA.recover(hash, signature) == OWNER ? IERC1271.isValidSignature.selector : bytes4(0xffffffff);
    }
}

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

    bytes32 constant EIP712_DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );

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
    bytes32 public domainSeparator;

    function setUp() public {
        maker = vm.addr(makerPK);
        authority = vm.addr(authorityPK);
        taker = address(this);
        exclusivityDeadline = uint40(block.timestamp + 30);
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.LimitSwapVMRouter(address(0), address(0), address(this), "SwapVM", "1.0.0");

        (, string memory name, string memory version, uint256 chainId, address verifyingContract,,) =
            IERC5267(address(swapVM)).eip712Domain();
        domainSeparator = keccak256(abi.encode(
            EIP712_DOMAIN_TYPEHASH, keccak256(bytes(name)), keccak256(bytes(version)), chainId, verifyingContract
        ));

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
    /// SimpleSettle -> StaticBalances -> FeeProtocolSurplus -> Whitelist(GOOD)
    ///   /* false */ feeProtocolBad  -> Exclusive(EXCL) -> OnlyTakerTokenBalanceNonZero -> Jump(AUCT)
    /// GOOD:
    ///   /* true  */ feeProtocolGood -> Exclusive(EXCL)
    /// AUCT:
    ///   PiecewiseLinearSurcharge -> RequireMinRate -> InvalidateToken -> LimitSwap -> Jump(0xffff)
    /// EXCL:
    ///   RequireMinRate -> InvalidateToken
    function _buildOrder(bool sell) internal view returns (ISwapVM.Order memory) {
        return _buildOrder(sell, BALANCE_A, BALANCE_B, authority, exclusivityDeadline);
    }

    function _buildOrder(
        bool sell, uint256 balanceA, uint256 balanceB, address _authority, uint40 _deadline
    ) internal view returns (ISwapVM.Order memory) {
        address[] memory allowed = new address[](1);
        allowed[0] = whitelistedTaker;

        bytes memory prefix = bytes.concat(
            SimpleSettle.build(),
            StaticBalances.build(balanceA, balanceB),
            FeeProtocolSurplus.build(sell, uint128(sell ? balanceA : balanceB))
        );
        bytes memory feeBad = _buildFeeProtocol(sell, FEE_BAD_BPS, SURPLUS_BPS);
        bytes memory feeGood = _buildFeeProtocol(sell, FEE_GOOD_BPS, SURPLUS_BPS);
        bytes memory accessCheck = OnlyTakerTokenBalanceNonZero.build(address(accessToken));
        bytes memory invalidate = sell ? InvalidateTokenOut.build() : InvalidateTokenIn.build();
        bytes memory minRate = RequireMinRate.build(1e18, 2e18);
        bytes memory auction = bytes.concat(
            _buildAuction(sell),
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
            Exclusive.build(exclPC, sell, address(tokenA), address(tokenB), _deadline, _authority),
            accessCheck,
            Jump.build(auctPC),
            feeGood,
            Exclusive.build(exclPC, sell, address(tokenA), address(tokenB), _deadline, _authority),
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

    function _buildFeeProtocol(bool isTokenIn, uint24 feeBps, uint24 surplusBps) internal view returns (bytes memory) {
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
    function _buildAuction(bool sell) internal view returns (bytes memory) {
        uint16[] memory durations = new uint16[](1);
        uint24[] memory scales = new uint24[](2);
        durations[0] = AUCTION_DURATION;
        scales[0] = AUCTION_START_SCALE;

        return PiecewiseLinearSurcharge.build(sell, exclusivityDeadline, durations, scales);
    }

    /// @dev Builds a Quote with default `exclusivityDeadline` and `takerAmount` derived from `isExactIn`
    function _buildQuote(
        uint64 nonce, uint256 amountIn, uint256 amountOut, bool isExactIn
    ) internal view returns (Quote memory) {
        return Quote({
            fillDeadline: exclusivityDeadline,
            nonce: nonce,
            amountIn: amountIn,
            amountOut: amountOut,
            takerAmount: isExactIn ? amountOut : amountIn
        });
    }

    function _buildFullFillQuote(uint256 amountIn, uint256 amountOut, bool isExactIn) internal view returns (Quote memory) {
        return _buildQuote(0, amountIn, amountOut, isExactIn);
    }

    /// @dev Signs an Exclusive quote with `authorityPK` and encodes it with `0x01` prefix as `Optional::Some([fillDeadline, nonce, quotedAmount, takerAmount, signature])`
    function _signAuthorityQuote(
        bytes32 orderHash, address _taker, Quote memory q, bool sell
    ) internal view returns (bytes memory) {
        return _signQuote(authorityPK, orderHash, _taker, q, sell);
    }

    function _signQuote(
        uint256 pk, bytes32 orderHash, address _taker, Quote memory q, bool sell
    ) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(abi.encode(
            Exclusive.EXCLUSIVE_TYPEHASH, orderHash, _taker, q.fillDeadline, q.nonce, q.amountIn, q.amountOut
        ));
        (bytes32 r, bytes32 vs) = vm.signCompact(pk, MessageHashUtils.toTypedDataHash(domainSeparator, structHash));
        uint256 quotedAmount = sell ? q.amountIn : q.amountOut;
        return abi.encodePacked(uint8(1), q.fillDeadline, q.nonce, quotedAmount, q.takerAmount, r, vs);
    }

    /// @dev TraitsHelper does not pass `instructionsArgs`, so the taker data is built by the library
    function _buildTakerData(
        ISwapVM.Order memory order, bool isExactIn, bytes memory instructionsArgs
    ) internal view returns (bytes memory) {
        return _buildTakerData(order, isExactIn, true, instructionsArgs);
    }

    function _buildTakerData(
        ISwapVM.Order memory order, bool isExactIn, bool isAToB, bytes memory instructionsArgs
    ) internal view returns (bytes memory) {
        (bytes32 r, bytes32 vs) = vm.signCompact(makerPK, swapVM.hash(order));
        TakerTraitsLib.Args memory args;
        args.isExactIn = isExactIn;
        args.isAToB = isAToB;
        args.instructionsArgs = instructionsArgs;
        args.signature = abi.encodePacked(r, vs);
        return TakerTraitsLib.build(args);
    }

    /// @dev Returns (tokenA balance, tokenB balance)
    function _balances(address account) internal view returns (uint256 balanceA, uint256 balanceB) {
        return (tokenA.balanceOf(account), tokenB.balanceOf(account));
    }

    function _makerBalances() internal view returns (uint256 balanceA, uint256 balanceB) {
        return _balances(maker);
    }

    function _takerBalances() internal view returns (uint256 balanceA, uint256 balanceB) {
        return _balances(taker);
    }

    /* === TEST CASES === */

    /* Test cases for sell and isExactIn combinations */

    function test_Exclusive_Sell_ExactIn_FullFill() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B); // 100e18 net, 200e18 full order
        uint256 expectedFee = quotedAmountIn * FEE_BAD_BPS / FeeProtocol.BPS; // 0.5e18
        uint256 grossAmountIn = quotedAmountIn + expectedFee; // 100.5e18

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true), true
        );
        bytes memory takerData = _buildTakerData(order, true, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossAmountIn, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, quotedAmountOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_Sell_ExactOut_FullFill() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B); // 100e18 net, 200e18 full order
        uint256 expectedFee = quotedAmountIn * FEE_BAD_BPS / FeeProtocol.BPS; // 0.5e18
        uint256 grossAmountIn = quotedAmountIn + expectedFee; // 100.5e18

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, false), true
        );
        bytes memory takerData = _buildTakerData(order, false, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, quotedAmountOut, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, quotedAmountOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_Buy_ExactIn_FullFill() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B); // 100e18 full order, 200e18 gross
        uint256 expectedFee = quotedAmountOut * FEE_BAD_BPS / (FeeProtocol.BPS + FEE_BAD_BPS);
        uint256 netAmountOut = quotedAmountOut - expectedFee;

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true), false
        );
        bytes memory takerData = _buildTakerData(order, true, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeBBefore = tokenB.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, quotedAmountIn, takerData);

        assertEq(amountIn, quotedAmountIn, "amountIn");
        assertEq(amountOut, netAmountOut, "net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent gross tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), quotedAmountIn, "taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netAmountOut, "taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), quotedAmountIn, "order 100% filled");
    }

    function test_Exclusive_Buy_ExactOut_FullFill() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        uint256 netAmountOut = BALANCE_B * FeeProtocol.BPS / (FeeProtocol.BPS + FEE_BAD_BPS);
        uint256 expectedFee = netAmountOut * FEE_BAD_BPS / FeeProtocol.BPS;
        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, netAmountOut + expectedFee);

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, false), false
        );
        bytes memory takerData = _buildTakerData(order, false, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeBBefore = tokenB.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, netAmountOut, takerData);

        assertEq(amountIn, quotedAmountIn, "amountIn");
        assertEq(amountOut, netAmountOut, "net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent gross tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), quotedAmountIn, "taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netAmountOut, "taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), quotedAmountIn, "order 100% filled");
    }

    /* Test cases for rate improvement */

    function test_Exclusive_Sell_ExactIn_ImprovedAmountIn() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B); // 100e18 quoted, 200e18 full order
        uint256 improvedAmountIn = 120e18; // +20e18 surplus over quoted and estimated
        uint256 flatFee = improvedAmountIn * FEE_BAD_BPS / FeeProtocol.BPS; // 0.6e18
        uint256 surplusFee = (improvedAmountIn - BALANCE_A) * SURPLUS_BPS / FeeProtocol.BPS; // 1e18
        uint256 grossAmountIn = improvedAmountIn + flatFee; // 120.6e18

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true), true
        );
        bytes memory takerData = _buildTakerData(order, true, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossAmountIn, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, improvedAmountIn - surplusFee, "maker received improved tokenA minus surplus fee");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, quotedAmountOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, flatFee + surplusFee, "feeReceiver got flat + surplus fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_Sell_ExactOut_ImprovedAmountIn() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B);
        uint256 improvedAmountIn = 120e18; // taker passes improved amountIn via takerAmount
        uint256 flatFee = improvedAmountIn * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 surplusFee = (improvedAmountIn - BALANCE_A) * SURPLUS_BPS / FeeProtocol.BPS;
        uint256 grossAmountIn = improvedAmountIn + flatFee;

        Quote memory q = _buildFullFillQuote(quotedAmountIn, quotedAmountOut, false);
        q.takerAmount = improvedAmountIn;
        bytes memory takerData = _buildTakerData(order, false, _signAuthorityQuote(orderHash, taker, q, true));

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, quotedAmountOut, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, improvedAmountIn - surplusFee, "maker received improved tokenA minus surplus fee");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, quotedAmountOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, flatFee + surplusFee, "feeReceiver got flat + surplus fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_Buy_ExactIn_ImprovedAmountOut() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B);
        uint256 improvedAmountOut = 180e18; // taker takes 20e18 less tokenB via takerAmount
        uint256 flatFee = improvedAmountOut * FEE_BAD_BPS / (FeeProtocol.BPS + FEE_BAD_BPS);
        uint256 surplusFee = (BALANCE_B - improvedAmountOut) * SURPLUS_BPS / FeeProtocol.BPS; // 1e18
        uint256 netAmountOut = improvedAmountOut - flatFee;

        Quote memory q = _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true);
        q.takerAmount = improvedAmountOut;
        bytes memory takerData = _buildTakerData(order, true, _signAuthorityQuote(orderHash, taker, q, false));

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeBBefore = tokenB.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, quotedAmountIn, takerData);

        assertEq(amountIn, quotedAmountIn, "amountIn");
        assertEq(amountOut, netAmountOut, "net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), improvedAmountOut + surplusFee, "maker sent improved tokenB + surplus fee");
        assertEq(takerABefore - tokenA.balanceOf(taker), quotedAmountIn, "taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netAmountOut, "taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, flatFee + surplusFee, "feeReceiver got flat + surplus fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), quotedAmountIn, "order 100% filled");
    }

    function test_Exclusive_Buy_ExactOut_ImprovedAmountOut() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B);
        uint256 netAmountOut = 180e18; // taker requests less tokenB via swap amount
        uint256 flatFee = netAmountOut * FEE_BAD_BPS / FeeProtocol.BPS; // 0.9e18
        uint256 improvedAmountOut = netAmountOut + flatFee; // 180.9e18 gross from maker
        uint256 surplusFee = (BALANCE_B - improvedAmountOut) * SURPLUS_BPS / FeeProtocol.BPS;

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, false), false
        );
        bytes memory takerData = _buildTakerData(order, false, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeBBefore = tokenB.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, netAmountOut, takerData);

        assertEq(amountIn, quotedAmountIn, "amountIn");
        assertEq(amountOut, netAmountOut, "net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), improvedAmountOut + surplusFee, "maker sent improved tokenB + surplus fee");
        assertEq(takerABefore - tokenA.balanceOf(taker), quotedAmountIn, "taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netAmountOut, "taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, flatFee + surplusFee, "feeReceiver got flat + surplus fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), quotedAmountIn, "order 100% filled");
    }

    /* Test cases for partial fills */

    function test_Exclusive_Sell_PartialFills() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Fill 1: 40% with nonce = 1
        (uint256 in1, uint256 out1) = (40e18, 80e18);
        uint256 fee1 = in1 * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 gross1 = in1 + fee1;

        bytes memory takerData1 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(1, in1, out1, true), true)
        );
        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, gross1, takerData1);

        assertEq(amountIn, gross1, "fill 1 gross amountIn");
        assertEq(amountOut, out1, "fill 1 amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, in1, "fill 1 maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), out1, "fill 1 maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), gross1, "fill 1 taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, out1, "fill 1 taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, fee1, "fill 1 feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), out1, "order 40% filled");

        // Fill 2: remaining 60% with nonce = 2
        (uint256 in2, uint256 out2) = (60e18, 120e18);
        uint256 fee2 = in2 * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 gross2 = in2 + fee2;

        bytes memory takerData2 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(2, in2, out2, true), true)
        );
        (makerABefore, makerBBefore) = _makerBalances();
        (takerABefore, takerBBefore) = _takerBalances();
        feeABefore = tokenA.balanceOf(feeReceiver);

        (amountIn, amountOut,) = swapVM.swap(order, gross2, takerData2);

        assertEq(amountIn, gross2, "fill 2 gross amountIn");
        assertEq(amountOut, out2, "fill 2 amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, in2, "fill 2 maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), out2, "fill 2 maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), gross2, "fill 2 taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, out2, "fill 2 taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, fee2, "fill 2 feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), BALANCE_B, "order 100% filled");
    }

    function test_Exclusive_Buy_PartialFills() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        // Fill 1: 40% with nonce = 1
        (uint256 in1, uint256 out1) = (40e18, 80e18);
        uint256 fee1 = out1 * FEE_BAD_BPS / (FeeProtocol.BPS + FEE_BAD_BPS);
        uint256 netOut1 = out1 - fee1;

        bytes memory takerData1 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(1, in1, out1, true), false)
        );
        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeBBefore = tokenB.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, in1, takerData1);

        assertEq(amountIn, in1, "fill 1 amountIn");
        assertEq(amountOut, netOut1, "fill 1 net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, in1, "fill 1 maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), out1, "fill 1 maker sent gross tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), in1, "fill 1 taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netOut1, "fill 1 taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, fee1, "fill 1 feeReceiver got flat fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), in1, "order 40% filled");

        // Fill 2: remaining 60% with nonce = 2
        (uint256 in2, uint256 out2) = (60e18, 120e18);
        uint256 fee2 = out2 * FEE_BAD_BPS / (FeeProtocol.BPS + FEE_BAD_BPS);
        uint256 netOut2 = out2 - fee2;

        bytes memory takerData2 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(2, in2, out2, true), false)
        );
        (makerABefore, makerBBefore) = _makerBalances();
        (takerABefore, takerBBefore) = _takerBalances();
        feeBBefore = tokenB.balanceOf(feeReceiver);

        (amountIn, amountOut,) = swapVM.swap(order, in2, takerData2);

        assertEq(amountIn, in2, "fill 2 amountIn");
        assertEq(amountOut, netOut2, "fill 2 net amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, in2, "fill 2 maker received tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), out2, "fill 2 maker sent gross tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), in2, "fill 2 taker sent tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, netOut2, "fill 2 taker received net tokenB");
        assertEq(tokenB.balanceOf(feeReceiver) - feeBBefore, fee2, "fill 2 feeReceiver got flat fee");
        assertEq(swapVM.tokenInInvalidators(maker, orderHash, address(tokenA)), BALANCE_A, "order 100% filled");
    }

    function test_Exclusive_PartialFill_ExactHalfUsesBitmap() public {
        // Sell order: exact 50% (balanceOut >> 1) writes bitmap even with nonce = 0, preventing replay
        ISwapVM.Order memory sellOrder = _buildOrder(true);
        (uint256 inHalf, uint256 outHalf) = (BALANCE_A >> 1, BALANCE_B >> 1);
        uint256 grossIn = inHalf + inHalf * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory sellData = _buildTakerData(
            sellOrder, true, _signAuthorityQuote(swapVM.hash(sellOrder), taker, _buildQuote(0, inHalf, outHalf, true), true)
        );
        swapVM.swap(sellOrder, grossIn, sellData);

        vm.expectRevert(Exclusive.ExclusiveFillReplayDetected.selector);
        swapVM.swap(sellOrder, grossIn, sellData);

        // Buy order: exact 50% (balanceIn >> 1) writes bitmap, preventing replay
        ISwapVM.Order memory buyOrder = _buildOrder(false);
        bytes memory buyData = _buildTakerData(
            buyOrder, true, _signAuthorityQuote(swapVM.hash(buyOrder), taker, _buildQuote(1, inHalf, outHalf, true), false)
        );
        swapVM.swap(buyOrder, inHalf, buyData);

        vm.expectRevert(Exclusive.ExclusiveFillReplayDetected.selector);
        swapVM.swap(buyOrder, inHalf, buyData);
    }

    function test_Exclusive_PartialFill_OverHalfSkipsBitmap() public {
        // Sell order: (balanceOut >> 1) + 1 skips bitmap; replay is blocked by InvalidateTokenOut, nonce stays unused
        ISwapVM.Order memory order1 = _buildOrder(true);
        bytes32 hash1 = swapVM.hash(order1);
        (uint256 inOverHalf, uint256 outOverHalf) = ((BALANCE_A >> 1) + 1, (BALANCE_B >> 1) + 1);
        uint256 grossIn = inOverHalf + inOverHalf * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory data1 = _buildTakerData(
            order1, true, _signAuthorityQuote(hash1, taker, _buildQuote(99, inOverHalf, outOverHalf, true), true)
        );
        swapVM.swap(order1, grossIn, data1);

        // Replaying on same order fails at InvalidateTokenOut (2 * outOverHalf > BALANCE_B)
        vm.expectRevert(
            abi.encodeWithSelector(
                InvalidateTokenOut.InvalidateTokenOutExceeded.selector, outOverHalf * 2, outOverHalf, BALANCE_B
            )
        );
        swapVM.swap(order1, grossIn, data1);

        // Same nonce 99 was NOT consumed in bitmap, so a <=50% fill on another order with nonce 99 succeeds
        ISwapVM.Order memory order2 = _buildOrder(true, BALANCE_A, BALANCE_B, authority, exclusivityDeadline + 1);
        (uint256 inPart, uint256 outPart) = (40e18, 80e18);
        uint256 grossPart = inPart + inPart * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory data2 = _buildTakerData(
            order2, true, _signAuthorityQuote(swapVM.hash(order2), taker, _buildQuote(99, inPart, outPart, true), true)
        );
        swapVM.swap(order2, grossPart, data2);
        assertEq(swapVM.tokenOutInvalidators(maker, swapVM.hash(order2), address(tokenB)), outPart, "nonce 99 usable after >50% fill");
    }

    function test_Exclusive_PartialFill_OddBalanceBoundary() public {
        // Odd balanceOut = 201e18 + 1: floor(balanceOut/2) = 100.5e18 uses bitmap, +1 wei skips bitmap
        uint256 oddBalA = 100.5e18 + 1;
        uint256 oddBalB = 201e18 + 1;

        // floor(oddBalB / 2) = 100.5e18 -> uses bitmap -> replay reverts ExclusiveFillReplayDetected
        ISwapVM.Order memory orderFloor = _buildOrder(true, oddBalA, oddBalB, authority, exclusivityDeadline);
        (uint256 inFloor, uint256 outFloor) = (50.25e18 + 1, oddBalB >> 1);
        uint256 grossFloor = inFloor + inFloor * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory dataFloor = _buildTakerData(
            orderFloor, true, _signAuthorityQuote(swapVM.hash(orderFloor), taker, _buildQuote(10, inFloor, outFloor, true), true)
        );
        swapVM.swap(orderFloor, grossFloor, dataFloor);

        vm.expectRevert(Exclusive.ExclusiveFillReplayDetected.selector);
        swapVM.swap(orderFloor, grossFloor, dataFloor);

        // floor(oddBalB / 2) + 1 -> skips bitmap -> replay reverts InvalidateTokenOutExceeded
        ISwapVM.Order memory orderCeil = _buildOrder(true, oddBalA, oddBalB, authority, exclusivityDeadline + 1);
        (uint256 inCeil, uint256 outCeil) = (50.25e18 + 1, (oddBalB >> 1) + 1);
        uint256 grossCeil = inCeil + inCeil * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory dataCeil = _buildTakerData(
            orderCeil, true, _signAuthorityQuote(swapVM.hash(orderCeil), taker, _buildQuote(11, inCeil, outCeil, true), true)
        );
        swapVM.swap(orderCeil, grossCeil, dataCeil);

        vm.expectRevert(
            abi.encodeWithSelector(InvalidateTokenOut.InvalidateTokenOutExceeded.selector, outCeil * 2, outCeil, oddBalB)
        );
        swapVM.swap(orderCeil, grossCeil, dataCeil);
    }

    function test_Exclusive_PartialFill_ReplaySameNonceReverts() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 inPart, uint256 outPart) = (40e18, 80e18);
        uint256 grossIn = inPart + inPart * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(42, inPart, outPart, true), true)
        );

        swapVM.swap(order, grossIn, takerData);

        vm.expectRevert(Exclusive.ExclusiveFillReplayDetected.selector);
        swapVM.swap(order, grossIn, takerData);
    }

    function test_Exclusive_PartialFill_OverfillReverts() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Fill 1: 60%
        (uint256 in1, uint256 out1) = (60e18, 120e18);
        uint256 gross1 = in1 + in1 * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData1 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(1, in1, out1, true), true)
        );
        swapVM.swap(order, gross1, takerData1);

        // Fill 2: 50% (total 110% > 100%)
        (uint256 in2, uint256 out2) = (50e18, 100e18);
        uint256 gross2 = in2 + in2 * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData2 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(2, in2, out2, true), true)
        );
        vm.expectRevert(
            abi.encodeWithSelector(InvalidateTokenOut.InvalidateTokenOutExceeded.selector, out1 + out2, out2, BALANCE_B)
        );
        swapVM.swap(order, gross2, takerData2);
    }

    function test_Exclusive_PartialFill_QuoteDoesNotConsumeNonce() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 inPart, uint256 outPart) = (40e18, 80e18);
        uint256 grossIn = inPart + inPart * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(7, inPart, outPart, true), true)
        );

        (uint256 qIn, uint256 qOut,) = swapVM.quote(order, grossIn, takerData);
        assertEq(qIn, grossIn, "quote gross amountIn");
        assertEq(qOut, outPart, "quote amountOut");

        // Same nonce still succeeds in actual swap because quote runs in static context
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossIn, takerData);
        assertEq(amountIn, grossIn, "swap gross amountIn");
        assertEq(amountOut, outPart, "swap amountOut");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), outPart, "order 40% filled");
    }

    /* Test cases for whitelist, deadlines and fallback */

    function test_Exclusive_WhitelistedTaker_GoodFee() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B);
        uint256 expectedFee = quotedAmountIn * FEE_GOOD_BPS / FeeProtocol.BPS; // 0.1e18 (GOOD branch)
        uint256 grossAmountIn = quotedAmountIn + expectedFee;

        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, whitelistedTaker, _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true), true
        );
        bytes memory takerData = _buildTakerData(order, true, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _balances(whitelistedTaker);
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        vm.prank(whitelistedTaker);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossAmountIn, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(whitelistedTaker), grossAmountIn, "whitelisted taker sent gross tokenA");
        assertEq(tokenB.balanceOf(whitelistedTaker) - takerBBefore, quotedAmountOut, "whitelisted taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got GOOD fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_FillAfterExclusivityDeadline_ValidFillDeadline() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        (uint256 quotedAmountIn, uint256 quotedAmountOut) = (BALANCE_A, BALANCE_B);
        uint256 expectedFee = quotedAmountIn * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 grossAmountIn = quotedAmountIn + expectedFee;

        Quote memory q = _buildFullFillQuote(quotedAmountIn, quotedAmountOut, true);
        q.fillDeadline = exclusivityDeadline + 60;
        bytes memory takerData = _buildTakerData(order, true, _signAuthorityQuote(orderHash, taker, q, true));

        vm.warp(exclusivityDeadline + 10);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossAmountIn, takerData);

        assertEq(amountIn, grossAmountIn, "gross amountIn");
        assertEq(amountOut, quotedAmountOut, "amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, quotedAmountIn, "maker received net tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), quotedAmountOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, quotedAmountOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), quotedAmountOut, "order 100% filled");
    }

    function test_Exclusive_Fallback_None_AfterExclusivityDeadline() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Mid-auction: +12.5% surcharge over limit rate (112.5e18 net tokenA for 200e18 tokenB)
        vm.warp(exclusivityDeadline + AUCTION_DURATION / 2);

        (uint256 auctionNetIn, uint256 expectedOut) = (112.5e18, BALANCE_B);
        uint256 flatFee = auctionNetIn * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 surplusFee = (auctionNetIn - BALANCE_A) * SURPLUS_BPS / FeeProtocol.BPS;
        uint256 grossAmountIn = auctionNetIn + flatFee;

        bytes memory takerData = _buildTakerData(order, false, hex"00");

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, expectedOut, takerData);

        assertEq(amountIn, grossAmountIn, "auction gross amountIn");
        assertEq(amountOut, expectedOut, "auction amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, auctionNetIn - surplusFee, "maker received auction net minus surplus fee");
        assertEq(makerBBefore - tokenB.balanceOf(maker), expectedOut, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent auction gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, expectedOut, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, flatFee + surplusFee, "feeReceiver got flat + surplus fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), expectedOut, "order 100% filled");
    }

    function test_Exclusive_Fallback_ExpiredFillDeadline_AfterExclusivityDeadline() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Quote expired at exclusivityDeadline; warp past auction end -> limit rate fallback
        bytes memory expiredArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, false), true
        );
        bytes memory takerData = _buildTakerData(order, false, expiredArgs);

        vm.warp(exclusivityDeadline + AUCTION_DURATION);

        uint256 expectedFee = BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 grossAmountIn = BALANCE_A + expectedFee;

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, BALANCE_B, takerData);

        assertEq(amountIn, grossAmountIn, "fallback gross amountIn");
        assertEq(amountOut, BALANCE_B, "fallback amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, BALANCE_A, "maker received limit tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), BALANCE_B, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(taker), grossAmountIn, "taker sent gross tokenA");
        assertEq(tokenB.balanceOf(taker) - takerBBefore, BALANCE_B, "taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got flat fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), BALANCE_B, "order 100% filled");
    }

    function test_Exclusive_Fallback_WhitelistedTaker_NoAccessToken() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // whitelistedTaker has 0 accessToken, GOOD branch skips OnlyTakerTokenBalanceNonZero
        assertEq(accessToken.balanceOf(whitelistedTaker), 0, "whitelistedTaker has no accessToken");
        vm.warp(exclusivityDeadline + AUCTION_DURATION);

        uint256 expectedFee = BALANCE_A * FEE_GOOD_BPS / FeeProtocol.BPS;
        uint256 grossAmountIn = BALANCE_A + expectedFee;
        bytes memory takerData = _buildTakerData(order, false, hex"00");

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _balances(whitelistedTaker);
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        vm.prank(whitelistedTaker);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, BALANCE_B, takerData);

        assertEq(amountIn, grossAmountIn, "fallback gross amountIn with GOOD fee");
        assertEq(amountOut, BALANCE_B, "fallback amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, BALANCE_A, "maker received limit tokenA");
        assertEq(makerBBefore - tokenB.balanceOf(maker), BALANCE_B, "maker sent tokenB");
        assertEq(takerABefore - tokenA.balanceOf(whitelistedTaker), grossAmountIn, "whitelisted taker sent gross tokenA");
        assertEq(tokenB.balanceOf(whitelistedTaker) - takerBBefore, BALANCE_B, "whitelisted taker received tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, expectedFee, "feeReceiver got GOOD fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), BALANCE_B, "order 100% filled");
    }

    function test_Exclusive_Fallback_NonWhitelisted_NoAccessToken_Reverts() public {
        ISwapVM.Order memory order = _buildOrder(true);
        address stranger = address(0x2222);
        tokenA.mint(stranger, 1000e18);
        vm.prank(stranger);
        tokenA.approve(address(swapVM), type(uint256).max);

        vm.warp(exclusivityDeadline + AUCTION_DURATION);
        bytes memory takerData = _buildTakerData(order, false, hex"00");

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(OnlyTakerTokenBalanceNonZero.TakerTokenBalanceIsZero.selector, address(accessToken)));
        swapVM.swap(order, BALANCE_B, takerData);
    }

    /* Test cases for reverts and security */

    function test_Exclusive_Revert_NoneBeforeExclusivityDeadline() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes memory takerData = _buildTakerData(order, false, hex"00");

        vm.expectRevert(Exclusive.ExclusiveSignatureRequired.selector);
        swapVM.swap(order, BALANCE_B, takerData);

        // Boundary: block.timestamp == exclusivityDeadline is still exclusive
        vm.warp(exclusivityDeadline);
        vm.expectRevert(Exclusive.ExclusiveSignatureRequired.selector);
        swapVM.swap(order, BALANCE_B, takerData);
    }

    function test_Exclusive_Revert_ExpiredFillDeadlineBeforeExclusivityDeadline() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        Quote memory q = _buildFullFillQuote(BALANCE_A, BALANCE_B, false);
        q.fillDeadline = uint40(block.timestamp);
        bytes memory takerData = _buildTakerData(order, false, _signAuthorityQuote(orderHash, taker, q, true));

        vm.warp(block.timestamp + 1); // fillDeadline < timestamp <= exclusivityDeadline
        vm.expectRevert(Exclusive.ExclusiveSignatureExpired.selector);
        swapVM.swap(order, BALANCE_B, takerData);
    }

    function test_Exclusive_Revert_DirectionMismatch() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes memory takerData = _buildTakerData(order, true, false, hex"00"); // isAToB = false

        vm.expectRevert(Exclusive.ExclusiveDirectionMismatch.selector);
        swapVM.swap(order, BALANCE_B, takerData);
    }

    function test_Exclusive_Revert_InvalidSignature_WrongSigner() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        uint256 grossAmountIn = BALANCE_A + BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory badArgs = _signQuote(makerPK, orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true);
        bytes memory takerData = _buildTakerData(order, true, badArgs);

        vm.expectRevert(Exclusive.ExclusiveInvalidAuthoritySignature.selector);
        swapVM.swap(order, grossAmountIn, takerData);
    }

    function test_Exclusive_Revert_InvalidSignature_WrongTaker() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        uint256 grossAmountIn = BALANCE_A + BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory argsForOther = _signAuthorityQuote(
            orderHash, whitelistedTaker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true
        );
        bytes memory takerData = _buildTakerData(order, true, argsForOther);

        vm.expectRevert(Exclusive.ExclusiveInvalidAuthoritySignature.selector);
        swapVM.swap(order, grossAmountIn, takerData);
    }

    function test_Exclusive_Revert_InvalidSignature_TamperedInvalidatedAmount() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        uint256 grossAmountIn = BALANCE_A + BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        Quote memory q = _buildFullFillQuote(BALANCE_A, BALANCE_B, true);
        q.takerAmount = BALANCE_B + 1; // tampered amountOut does not match signed amountOut
        bytes memory takerData = _buildTakerData(order, true, _signAuthorityQuote(orderHash, taker, q, true));

        vm.expectRevert(Exclusive.ExclusiveInvalidAuthoritySignature.selector);
        swapVM.swap(order, grossAmountIn, takerData);
    }

    function test_Exclusive_Revert_Sell_AmountInWorseThanQuoted() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // isExactIn: taker sends less than quotedAmountIn
        bytes memory argsExactIn = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true
        );
        uint256 worseNetIn = BALANCE_A - 1e18;
        uint256 worseGrossIn = worseNetIn + worseNetIn * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerDataExactIn = _buildTakerData(order, true, argsExactIn);
        vm.expectRevert(Exclusive.ExclusiveAmountInWorseThanQuoted.selector);
        swapVM.swap(order, worseGrossIn, takerDataExactIn);

        // isExactOut: taker supplies takerAmount < quotedAmountIn
        Quote memory q = _buildFullFillQuote(BALANCE_A, BALANCE_B, false);
        q.takerAmount = worseNetIn;
        bytes memory takerDataExactOut = _buildTakerData(order, false, _signAuthorityQuote(orderHash, taker, q, true));
        vm.expectRevert(Exclusive.ExclusiveAmountInWorseThanQuoted.selector);
        swapVM.swap(order, BALANCE_B, takerDataExactOut);
    }

    function test_Exclusive_Revert_Buy_AmountOutWorseThanQuoted() public {
        ISwapVM.Order memory order = _buildOrder(false);
        bytes32 orderHash = swapVM.hash(order);

        // isExactIn: taker supplies takerAmount > quotedAmountOut
        Quote memory q = _buildFullFillQuote(BALANCE_A, 180e18, true);
        q.takerAmount = 190e18;
        bytes memory takerDataExactIn = _buildTakerData(order, true, _signAuthorityQuote(orderHash, taker, q, false));
        vm.expectRevert(Exclusive.ExclusiveAmountOutWorseThanQuoted.selector);
        swapVM.swap(order, BALANCE_A, takerDataExactIn);

        // isExactOut: taker requests more than quotedAmountOut
        bytes memory takerDataExactOut = _buildTakerData(
            order, false, _signAuthorityQuote(orderHash, taker, _buildFullFillQuote(BALANCE_A, 180e18, false), false)
        );
        vm.expectRevert(Exclusive.ExclusiveAmountOutWorseThanQuoted.selector);
        swapVM.swap(order, 190e18, takerDataExactOut);
    }

    function test_Exclusive_Revert_InsufficientTakerArgs() public {
        ISwapVM.Order memory order = _buildOrder(true);

        // Empty instructionsArgs -> missing 1-byte Option tag
        bytes memory emptyArgsData = _buildTakerData(order, false, "");
        vm.expectRevert(abi.encodeWithSelector(ContextLib.InsufficientTakerArgs.selector, 1, 0));
        swapVM.swap(order, BALANCE_B, emptyArgsData);

        // Option::Some tag without full 141-byte payload
        bytes memory truncatedArgsData = _buildTakerData(order, false, hex"01deadbeef");
        vm.expectRevert(abi.encodeWithSelector(ContextLib.InsufficientTakerArgs.selector, 141, 4));
        swapVM.swap(order, BALANCE_B, truncatedArgsData);
    }

    function test_Exclusive_Revert_MinRateViolated() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Authority signs a quote worse than RequireMinRate(1e18, 2e18): 90e18 for 200e18
        (uint256 badIn, uint256 outAmt) = (90e18, BALANCE_B);
        uint256 grossIn = badIn + badIn * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildFullFillQuote(badIn, outAmt, true), true)
        );

        vm.expectRevert(
            abi.encodeWithSelector(RequireMinRate.RequireMinRateFailed.selector, badIn, outAmt, 1e18, 2e18)
        );
        swapVM.swap(order, grossIn, takerData);
    }

    /* Test cases for bitmap scoping, EIP-712 and edge cases */

    function test_Exclusive_Bitmap_SameNonceAcrossTwoOrdersReverts() public {
        ISwapVM.Order memory order1 = _buildOrder(true, BALANCE_A, BALANCE_B, authority, exclusivityDeadline);
        ISwapVM.Order memory order2 = _buildOrder(true, BALANCE_A, BALANCE_B, authority, exclusivityDeadline + 1);

        (uint256 inPart, uint256 outPart) = (40e18, 80e18);
        uint256 grossIn = inPart + inPart * FEE_BAD_BPS / FeeProtocol.BPS;

        // Fill 40% on order1 with nonce = 77
        bytes memory data1 = _buildTakerData(
            order1, true, _signAuthorityQuote(swapVM.hash(order1), taker, _buildQuote(77, inPart, outPart, true), true)
        );
        swapVM.swap(order1, grossIn, data1);

        // Same authority & same nonce = 77 on order2 must revert (bitmap is scoped per authority)
        bytes memory data2 = _buildTakerData(
            order2, true, _signAuthorityQuote(swapVM.hash(order2), taker, _buildQuote(77, inPart, outPart, true), true)
        );
        vm.expectRevert(Exclusive.ExclusiveFillReplayDetected.selector);
        swapVM.swap(order2, grossIn, data2);
    }

    function test_Exclusive_Bitmap_SlotBoundaryAndDifferentAuthorities() public {
        ISwapVM.Order memory order1 = _buildOrder(true);
        bytes32 hash1 = swapVM.hash(order1);

        // Nonces 255, 256 (slot boundary) and type(uint64).max on the same order do not collide
        (uint256 inPart, uint256 outPart) = (25e18, 50e18);
        uint256 grossIn = inPart + inPart * FEE_BAD_BPS / FeeProtocol.BPS;

        uint64[3] memory nonces = [uint64(255), uint64(256), type(uint64).max];
        for (uint256 i; i < nonces.length; i++) {
            bytes memory data = _buildTakerData(
                order1, true, _signAuthorityQuote(hash1, taker, _buildQuote(nonces[i], inPart, outPart, true), true)
            );
            swapVM.swap(order1, grossIn, data);
        }
        assertEq(swapVM.tokenOutInvalidators(maker, hash1, address(tokenB)), outPart * 3, "3 fills across bitmap slots");

        // Different authority can independently reuse nonce 255
        uint256 authority2PK = 0x9999;
        ISwapVM.Order memory order2 = _buildOrder(true, BALANCE_A, BALANCE_B, vm.addr(authority2PK), exclusivityDeadline);
        bytes memory dataAuth2 = _buildTakerData(
            order2, true, _signQuote(authority2PK, swapVM.hash(order2), taker, _buildQuote(255, inPart, outPart, true), true)
        );
        swapVM.swap(order2, grossIn, dataAuth2);
        assertEq(swapVM.tokenOutInvalidators(maker, swapVM.hash(order2), address(tokenB)), outPart, "other authority unaffected");
    }

    function test_Exclusive_EIP712_CrossOrderReplayReverts() public {
        ISwapVM.Order memory order1 = _buildOrder(true, BALANCE_A, BALANCE_B, authority, exclusivityDeadline);
        ISwapVM.Order memory order2 = _buildOrder(true, BALANCE_A, BALANCE_B, authority, exclusivityDeadline + 1);

        uint256 grossIn = BALANCE_A + BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        // Signature signed for order1, submitted against order2
        bytes memory argsForOrder1 = _signAuthorityQuote(
            swapVM.hash(order1), taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true
        );
        bytes memory takerData = _buildTakerData(order2, true, argsForOrder1);

        vm.expectRevert(Exclusive.ExclusiveInvalidAuthoritySignature.selector);
        swapVM.swap(order2, grossIn, takerData);
    }

    function test_Exclusive_Deadline_ExactFillDeadlineSucceeds() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        uint256 grossIn = BALANCE_A + BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory takerData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true)
        );

        // Inclusive boundary: block.timestamp == fillDeadline == exclusivityDeadline
        vm.warp(exclusivityDeadline);
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossIn, takerData);
        assertEq(amountIn, grossIn, "gross amountIn at exact fillDeadline");
        assertEq(amountOut, BALANCE_B, "amountOut at exact fillDeadline");
    }

    function test_Exclusive_ERC1271Authority() public {
        MockERC1271Authority contractAuthority = new MockERC1271Authority(authority);
        ISwapVM.Order memory order = _buildOrder(true, BALANCE_A, BALANCE_B, address(contractAuthority), exclusivityDeadline);
        bytes32 orderHash = swapVM.hash(order);

        uint256 expectedFee = BALANCE_A * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 grossIn = BALANCE_A + expectedFee;

        // Invalid signer rejected by ERC-1271 authority
        bytes memory badData = _buildTakerData(
            order, true, _signQuote(makerPK, orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true)
        );
        vm.expectRevert(Exclusive.ExclusiveInvalidAuthoritySignature.selector);
        swapVM.swap(order, grossIn, badData);

        // Valid owner signature accepted by ERC-1271 authority
        bytes memory goodData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildFullFillQuote(BALANCE_A, BALANCE_B, true), true)
        );
        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossIn, goodData);
        assertEq(amountIn, grossIn, "ERC-1271 gross amountIn");
        assertEq(amountOut, BALANCE_B, "ERC-1271 amountOut");
    }

    function test_Exclusive_PartialFillThenAuctionFallback() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // Fill 1: 40% exclusively during exclusivity window
        (uint256 in1, uint256 out1) = (40e18, 80e18);
        uint256 gross1 = in1 + in1 * FEE_BAD_BPS / FeeProtocol.BPS;
        bytes memory data1 = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(1, in1, out1, true), true)
        );
        swapVM.swap(order, gross1, data1);
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), out1, "40% filled exclusively");

        // Fill 2: remaining 60% via mid-auction fallback (+12.5% surcharge: 60e18 * 1.125 = 67.5e18 net)
        vm.warp(exclusivityDeadline + AUCTION_DURATION / 2);
        (uint256 net2, uint256 out2) = (67.5e18, 120e18);
        uint256 flatFee2 = net2 * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 surplusFee2 = (net2 - 60e18) * SURPLUS_BPS / FeeProtocol.BPS;
        uint256 gross2 = net2 + flatFee2;

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, out2, _buildTakerData(order, false, hex"00"));

        assertEq(amountIn, gross2, "auction fallback gross amountIn");
        assertEq(amountOut, out2, "auction fallback remaining amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, net2 - surplusFee2, "maker received net minus scaled surplus fee");
        assertEq(makerBBefore - tokenB.balanceOf(maker), out2, "maker sent remaining tokenB");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, flatFee2 + surplusFee2, "feeReceiver got flat + scaled surplus fee");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenB)), BALANCE_B, "order 100% filled");
    }

    function test_Exclusive_PartialFill_RateImprovementScaledSurplus() public {
        ISwapVM.Order memory order = _buildOrder(true);
        bytes32 orderHash = swapVM.hash(order);

        // 40% fill (80e18 tokenB out -> scaled surplusEstimation = 40e18 tokenA); taker pays 50e18 net (+10e18 surplus)
        (uint256 quotedIn, uint256 outPart, uint256 improvedIn) = (40e18, 80e18, 50e18);
        uint256 flatFee = improvedIn * FEE_BAD_BPS / FeeProtocol.BPS;
        uint256 surplusFee = (improvedIn - 40e18) * SURPLUS_BPS / FeeProtocol.BPS; // 5% of 10e18 = 0.5e18
        uint256 grossIn = improvedIn + flatFee;

        bytes memory takerData = _buildTakerData(
            order, true, _signAuthorityQuote(orderHash, taker, _buildQuote(5, quotedIn, outPart, true), true)
        );

        (uint256 makerABefore,) = _makerBalances();
        uint256 feeABefore = tokenA.balanceOf(feeReceiver);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, grossIn, takerData);

        assertEq(amountIn, grossIn, "gross amountIn");
        assertEq(amountOut, outPart, "partial amountOut");
        assertEq(tokenA.balanceOf(maker) - makerABefore, improvedIn - surplusFee, "maker received improved minus scaled surplus fee");
        assertEq(tokenA.balanceOf(feeReceiver) - feeABefore, flatFee + surplusFee, "feeReceiver got flat + scaled surplus fee");
    }

    function test_Exclusive_ReverseDirection() public {
        // Swap tokenB -> tokenA (tokenIn > tokenOut, direction == false, isAToB == false)
        tokenB.mint(taker, 1000e18);
        tokenB.approve(address(swapVM), type(uint256).max);
        tokenA.mint(maker, 1000e18);
        vm.prank(maker);
        tokenA.approve(address(swapVM), type(uint256).max);

        bytes memory prefix = bytes.concat(SimpleSettle.build(), StaticBalances.build(BALANCE_A, BALANCE_B));
        uint16 exclPC = uint16(prefix.length + Exclusive.sizeOf());
        bytes memory program = bytes.concat(
            prefix,
            Exclusive.build(exclPC, true, address(tokenB), address(tokenA), exclusivityDeadline, authority),
            InvalidateTokenOut.build()
        );
        ISwapVM.Order memory order = orders.MakerTraitsLibBuild(TraitsHelper.MakerTraitsLibArgs({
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
        bytes32 orderHash = swapVM.hash(order);

        // Wrong direction (isAToB = true) must revert
        bytes memory wrongDirData = _buildTakerData(order, true, true, hex"00");
        vm.expectRevert(Exclusive.ExclusiveDirectionMismatch.selector);
        swapVM.swap(order, BALANCE_A, wrongDirData);

        // Matching reverse direction (isAToB = false): taker gives BALANCE_B tokenB, receives BALANCE_A tokenA
        bytes memory exclusiveArgs = _signAuthorityQuote(
            orderHash, taker, _buildFullFillQuote(BALANCE_B, BALANCE_A, true), true
        );
        bytes memory takerData = _buildTakerData(order, true, false, exclusiveArgs);

        (uint256 makerABefore, uint256 makerBBefore) = _makerBalances();
        (uint256 takerABefore, uint256 takerBBefore) = _takerBalances();

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, BALANCE_B, takerData);

        assertEq(amountIn, BALANCE_B, "reverse amountIn (tokenB)");
        assertEq(amountOut, BALANCE_A, "reverse amountOut (tokenA)");
        assertEq(makerABefore - tokenA.balanceOf(maker), BALANCE_A, "maker sent tokenA");
        assertEq(tokenB.balanceOf(maker) - makerBBefore, BALANCE_B, "maker received tokenB");
        assertEq(tokenA.balanceOf(taker) - takerABefore, BALANCE_A, "taker received tokenA");
        assertEq(takerBBefore - tokenB.balanceOf(taker), BALANCE_B, "taker sent tokenB");
        assertEq(swapVM.tokenOutInvalidators(maker, orderHash, address(tokenA)), BALANCE_A, "reverse order 100% filled");
    }
}
