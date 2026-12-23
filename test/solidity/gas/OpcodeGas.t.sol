// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { Decay } from "../../../contracts/instructions/amm/Decay.sol";
import { DynamicBalances } from "../../../contracts/instructions/amm/DynamicBalances.sol";
import { PeggedSwap } from "../../../contracts/instructions/amm/PeggedSwap.sol";
import { XYCConcentrateSwap } from "../../../contracts/instructions/amm/XYCConcentrate.sol";
import { XYCSwap } from "../../../contracts/instructions/amm/XYCSwap.sol";
import { Deadline, Salt, Stop } from "../../../contracts/instructions/common/Controls.sol";
import { Jump, JumpIfDirection, JumpIfTokenIn, JumpIfTokenOut } from "../../../contracts/instructions/common/Jumps.sol";
import { PrivateOrder } from "../../../contracts/instructions/common/PrivateOrder.sol";
import { RequireMinRate } from "../../../contracts/instructions/common/RequireMinRate.sol";
import { OnlyTakerTokenBalanceGte, OnlyTakerTokenBalanceNonZero, OnlyTakerTokenSupplyShareGte, OnlyTxOriginTokenBalanceNonZero } from "../../../contracts/instructions/common/TokenValidators.sol";
import { ValidateSeriesEpoch } from "../../../contracts/instructions/common/ValidateSeriesEpoch.sol";
import { Whitelist } from "../../../contracts/instructions/common/Whitelist.sol";
import { WhitelistSequential } from "../../../contracts/instructions/common/WhitelistSequential.sol";
import { BaseFeeAdjuster } from "../../../contracts/instructions/limit/BaseFeeAdjuster.sol";
import { DutchAuction } from "../../../contracts/instructions/limit/DutchAuction.sol";
import { Exclusive } from "../../../contracts/instructions/limit/Exclusive.sol";
import { FillGridAdjuster } from "../../../contracts/instructions/limit/FillGridAdjuster.sol";
import { InvalidateBit } from "../../../contracts/instructions/limit/InvalidateBit.sol";
import { InvalidateTokenIn, InvalidateTokenOut } from "../../../contracts/instructions/limit/InvalidateToken.sol";
import { LimitSwap, LimitSwapFullAmount } from "../../../contracts/instructions/limit/LimitSwap.sol";
import { OraclePriceAdjuster } from "../../../contracts/instructions/limit/OraclePriceAdjuster.sol";
import { PiecewiseLinearSurcharge } from "../../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol";
import { StaticBalances } from "../../../contracts/instructions/limit/StaticBalances.sol";
import { Extruction } from "../../../contracts/instructions/mixin/Extruction.sol";
import { FeeFlatIn } from "../../../contracts/instructions/mixin/FeeFlatIn.sol";
import { FeeFlatOut } from "../../../contracts/instructions/mixin/FeeFlatOut.sol";
import { SimpleSettle } from "../../../contracts/instructions/settle/SimpleSettle.sol";

import { ISwapVM } from "../../../contracts/interfaces/ISwapVM.sol";

import { MakerTraitsLib } from "../../../contracts/libs/traits/MakerTraits.sol";
import { TakerTraitsLib } from "../../../contracts/libs/traits/TakerTraits.sol";

import { DeployCode, SwapVMRouter } from "../helpers/SwapVMTestSetup.sol";

import { MockExtruction } from "../mocks/MockExtruction.sol";
import { PriceOracleMock } from "../mocks/PriceOracleMock.sol";

import { dynamic } from "../utils/Dynamic.sol";

/// @title OpcodeGas
/// @notice Per-opcode gas on prod `SwapVMRouter`.
/// @dev Just is StaticBalances + LimitSwap — a 1:1 fill used as the baseline.
///   Each opcode is appended to Just. Snapshot = lastCall(Just+op) − lastCall(Just)
///   + 4/16 of that opcode's encoding (not ABI padding of `order.data`).
///   First Just call warms slots so the subtracted baseline is hot.
///   Extruction calls `MockExtruction`, which returns the registers unchanged.
contract OpcodeGas is Test {
    uint256 constant AMOUNT = 1e18;
    uint256 constant MAKER_PK = 0x1234;
    uint256 constant AUTHORITY_PK = 0x5678;
    bytes32 constant EIP712_DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );

    SwapVMRouter internal swapVM;
    TokenMock internal tokenA;
    TokenMock internal tokenB;
    PriceOracleMock[2] internal oracles;
    MockExtruction internal extruction;

    address internal maker;
    address internal taker;
    uint256 internal justExec;
    bytes internal just;

    function setUp() public {
        maker = vm.addr(MAKER_PK);
        taker = address(this);
        swapVM = DeployCode.SwapVMRouter(address(0), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token I", "TKI");
        tokenB = new TokenMock("Token J", "TKJ");
        if (address(tokenA) > address(tokenB)) (tokenA, tokenB) = (tokenB, tokenA);

        oracles[0] = new PriceOracleMock(1e8, block.timestamp);
        oracles[1] = new PriceOracleMock(2e8, block.timestamp);
        extruction = new MockExtruction();

        tokenA.mint(maker, 1e30);
        tokenB.mint(maker, 1e30);
        vm.prank(maker);
        tokenA.approve(address(swapVM), type(uint256).max);
        vm.prank(maker);
        tokenB.approve(address(swapVM), type(uint256).max);

        tokenA.mint(tx.origin, 1e30);
        tokenA.mint(taker, 1e30);
        tokenB.mint(taker, 1e30);
        tokenA.approve(address(swapVM), type(uint256).max);
        tokenB.approve(address(swapVM), type(uint256).max);
    }

    function test_gas() public {
        just = bytes.concat(
            StaticBalances.build(AMOUNT, AMOUNT),
            DutchAuction.build(true, uint40(block.timestamp), 0.99e18, 0.1e7),
            StaticBalances.build(AMOUNT, AMOUNT),
            LimitSwap.build(address(tokenA), address(tokenB))
        );
        // Cold Just, then hot Just — opcode runs are hot too.
        _measure(just, AMOUNT, true);
        justExec = _measure(just, AMOUNT, true);

        oracles[0].latestRoundData();
        oracles[1].latestRoundData();

        _snapshot("Stop", Stop.build());
        _snapshot("Salt", Salt.build(uint64(42)));
        _snapshot("Jump", Jump.build(type(uint16).max));
        _snapshot("Deadline", Deadline.build(type(uint32).max));
        _snapshot("OnlyTakerTokenBalanceNonZero", OnlyTakerTokenBalanceNonZero.build(address(tokenA)));
        _snapshot("OnlyTakerTokenBalanceGte", OnlyTakerTokenBalanceGte.build(address(tokenA), 1));
        _snapshot("OnlyTakerTokenSupplyShareGte", OnlyTakerTokenSupplyShareGte.build(address(tokenA), 0));
        _snapshot("OnlyTxOriginTokenBalanceNonZero", OnlyTxOriginTokenBalanceNonZero.build(address(tokenA)));
        _snapshot("PrivateOrder", PrivateOrder.build(taker));
        _snapshot("Whitelist", Whitelist.build(type(uint16).max, dynamic([taker])));
        _snapshot("WhitelistSequential", WhitelistSequential.build(uint40(block.timestamp), type(uint16).max, dynamic([taker]), dynamic([uint16(0)])));
        _snapshot("JumpIfDirection", JumpIfDirection.build(true, type(uint16).max));
        _snapshot("JumpIfTokenIn", JumpIfTokenIn.build(address(tokenA), type(uint16).max));
        _snapshot("JumpIfTokenOut", JumpIfTokenOut.build(address(tokenB), type(uint16).max));
        _snapshot("InvalidateBit", InvalidateBit.build(15));
        _snapshot("InvalidateTokenIn", InvalidateTokenIn.build());
        _snapshot("InvalidateTokenOut", InvalidateTokenOut.build());
        _snapshot("XYCSwap", XYCSwap.build());
        _snapshot("XYCConcentrateSwap", XYCConcentrateSwap.build(0.1e18, 5e18));
        _snapshot("LimitSwap", LimitSwap.build(address(tokenA), address(tokenB)));
        _snapshot("LimitSwapFullAmount", LimitSwapFullAmount.build(address(tokenA), address(tokenB)));
        _snapshot("PeggedSwap", PeggedSwap.build(50e18, 50e18, 10e27));
        _snapshot("FeeFlatIn", FeeFlatIn.build(0.10e7));
        _snapshot("FeeFlatOut", FeeFlatOut.build(0.10e7));
        _snapshot("StaticBalances", StaticBalances.build(AMOUNT, AMOUNT));
        _snapshot("DynamicBalances", DynamicBalances.build(AMOUNT, AMOUNT));
        _snapshot("DutchAuctionBalanceIn", DutchAuction.build(true, uint40(block.timestamp), 0.99e18, 0.1e7));
        _snapshot("DutchAuctionBalanceOut", DutchAuction.build(false, uint40(block.timestamp), 0.99e18, 0.1e7));
        _snapshot("PiecewiseLinearSurchargeBalanceIn", PiecewiseLinearSurcharge.build(true, uint40(1700000000), dynamic([uint16(3600)]), dynamic([uint24(type(uint24).max), type(uint24).max / 2 + 1])));
        _snapshot("PiecewiseLinearSurchargeBalanceOut", PiecewiseLinearSurcharge.build(false, uint40(1700000000), dynamic([uint16(3600)]), dynamic([uint24(type(uint24).max), type(uint24).max / 2 + 1])));
        _snapshot("Decay", Decay.build(155));
        _snapshot("RequireMinRate", RequireMinRate.build(1e18, 2.2e18));
        _snapshot("BaseFeeAdjusterBalanceIn", BaseFeeAdjuster.build(true, 25 gwei, 3500e18, 150_000));
        _snapshot("BaseFeeAdjusterBalanceOut", BaseFeeAdjuster.build(false, 25 gwei, 3500e18, 150_000));
        _snapshot("OraclePriceAdjusterBalanceIn_OneFeed", OraclePriceAdjuster.build(true, 1e18, 18, 18, _feed(false)));
        _snapshot("OraclePriceAdjusterBalanceIn_TwoFeeds", OraclePriceAdjuster.build(true, 1e18, 18, 18, _feeds(false, false)));
        _snapshot("OraclePriceAdjusterBalanceIn_OneInverseFeed", OraclePriceAdjuster.build(true, 0.4e18, 18, 18, _feed(true)));
        _snapshot("OraclePriceAdjusterBalanceIn_TwoInverseFeeds", OraclePriceAdjuster.build(true, 0.4e18, 18, 18, _feeds(true, true)));
        _snapshot("OraclePriceAdjusterBalanceOut_OneFeed", OraclePriceAdjuster.build(false, 1e18, 18, 18, _feed(false)));
        _snapshot("OraclePriceAdjusterBalanceOut_TwoFeeds", OraclePriceAdjuster.build(false, 1e18, 18, 18, _feeds(false, false)));
        _snapshot("OraclePriceAdjusterBalanceOut_OneInverseFeed", OraclePriceAdjuster.build(false, 0.4e18, 18, 18, _feed(true)));
        _snapshot("OraclePriceAdjusterBalanceOut_TwoInverseFeeds", OraclePriceAdjuster.build(false, 0.4e18, 18, 18, _feeds(true, true)));
        _snapshot("FillGridAdjusterBalanceIn_eIn", FillGridAdjuster.build(true, dynamic([uint24(0e7), 0.2e7, 0.4e7, 0.6e7, 0.8e7]), dynamic([uint24(0.1e7), 0.09e7, 0.07e7, 0.05e7, 0.02e7])), AMOUNT / 9, true);
        _snapshot("FillGridAdjusterBalanceOut_eIn", FillGridAdjuster.build(false, dynamic([uint24(0e7), 0.2e7, 0.4e7, 0.6e7, 0.8e7]), dynamic([uint24(0.1e7), 0.09e7, 0.07e7, 0.05e7, 0.02e7])), AMOUNT / 9, true);
        _snapshot("FillGridAdjusterBalanceIn_eOut", FillGridAdjuster.build(true, dynamic([uint24(0e7), 0.2e7, 0.4e7, 0.6e7, 0.8e7]), dynamic([uint24(0.1e7), 0.09e7, 0.07e7, 0.05e7, 0.02e7])), AMOUNT / 9, false);
        _snapshot("FillGridAdjusterBalanceOut_eOut", FillGridAdjuster.build(false, dynamic([uint24(0e7), 0.2e7, 0.4e7, 0.6e7, 0.8e7]), dynamic([uint24(0.1e7), 0.09e7, 0.07e7, 0.05e7, 0.02e7])), AMOUNT / 9, false);
        _snapshot("ValidateSeriesEpoch", ValidateSeriesEpoch.build(10, 0));
        _snapshot("Extruction", Extruction.build(address(extruction), ""));
        _snapshotExclusive("Exclusive_FullFill", AMOUNT, 0, true);
        _snapshotExclusive("Exclusive_PartialFill", AMOUNT / 2, 1, true);
        _snapshotExclusive("Exclusive_Fallback", AMOUNT, 0, false);
    }

    function _feed(bool isDenominator) private view returns (OraclePriceAdjuster.Feed[] memory feeds) {
        feeds = new OraclePriceAdjuster.Feed[](1);
        feeds[0] = OraclePriceAdjuster.Feed(8, isDenominator, type(uint24).max >> 1, address(oracles[0]));
    }

    function _feeds(bool isDenominatorA, bool isDenominatorB) private view returns (OraclePriceAdjuster.Feed[] memory feeds) {
        feeds = new OraclePriceAdjuster.Feed[](2);
        feeds[0] = OraclePriceAdjuster.Feed(8, isDenominatorA, type(uint24).max >> 1, address(oracles[0]));
        feeds[1] = OraclePriceAdjuster.Feed(7, isDenominatorB, type(uint24).max >> 1, address(oracles[1]));
    }

    function _snapshot(string memory name, bytes memory opcode) private {
        _snapshot(name, opcode, AMOUNT, true);
    }

    function _snapshot(string memory name, bytes memory opcode, uint256 amount, bool exactIn) private {
        uint256 opExecGas = _measure(bytes.concat(just, opcode), amount, exactIn, "");
        vm.snapshotValue("OpcodeGas", name, opExecGas - justExec + _calldataGas(opcode));
    }

    function _snapshotExclusive(string memory name, uint256 amount, uint64 nonce, bool withSig) private {
        address authority = vm.addr(AUTHORITY_PK);
        uint40 exclusivityDeadline = withSig ? uint40(block.timestamp + 30) : uint40(block.timestamp - 1);
        bytes memory opcode = Exclusive.build(type(uint16).max, true, address(tokenA), address(tokenB), exclusivityDeadline, authority);
        bytes memory program = bytes.concat(just, opcode);
        bytes memory instructionsArgs = withSig ? _exclusiveArgs(program, amount, nonce) : bytes(hex"00");

        uint256 opExecGas = _measure(program, amount, true, instructionsArgs);
        vm.snapshotValue("OpcodeGas", name, opExecGas - justExec + _calldataGas(opcode) + _calldataGas(instructionsArgs));
    }

    function _exclusiveArgs(bytes memory program, uint256 amount, uint64 nonce) private view returns (bytes memory) {
        ISwapVM.Order memory order = _buildOrder(program);
        uint40 fillDeadline = uint40(block.timestamp + 30);
        bytes32 domainSeparator = keccak256(abi.encode(
            EIP712_DOMAIN_TYPEHASH, keccak256("SwapVM"), keccak256("1.0.0"), block.chainid, address(swapVM)
        ));
        bytes32 structHash = keccak256(abi.encode(
            Exclusive.EXCLUSIVE_TYPEHASH, swapVM.hash(order), taker, fillDeadline, nonce, amount, amount
        ));
        (bytes32 r, bytes32 vs) = vm.signCompact(AUTHORITY_PK, MessageHashUtils.toTypedDataHash(domainSeparator, structHash));
        return abi.encodePacked(uint8(1), fillDeadline, nonce, amount, amount, r, vs);
    }

    function _calldataGas(bytes memory data) private pure returns (uint256 gas) {
        for (uint256 i; i < data.length; i++) {
            gas += data[i] == 0 ? 4 : 16;
        }
    }

    function _buildOrder(bytes memory program) private view returns (ISwapVM.Order memory) {
        return MakerTraitsLib.build(MakerTraitsLib.Args({
            maker: maker,
            receiver: address(0),
            tokenA: address(tokenA),
            tokenB: address(tokenB),
            shouldUnwrapWeth: false,
            useAquaInsteadOfSignature: false,
            allowZeroAmountIn: false,
            usePermit2: false,
            hasPreTransferInHook: false,
            hasPostTransferInHook: false,
            hasPreTransferOutHook: false,
            hasPostTransferOutHook: false,
            preTransferInTarget: address(0),
            preTransferInData: "",
            postTransferInTarget: address(0),
            postTransferInData: "",
            preTransferOutTarget: address(0),
            preTransferOutData: "",
            postTransferOutTarget: address(0),
            postTransferOutData: "",
            program: bytes.concat(SimpleSettle.build(), program)
        }));
    }

    function _measure(bytes memory program, uint256 amount, bool exactIn) private returns (uint256) {
        return _measure(program, amount, exactIn, "");
    }

    function _measure(bytes memory program, uint256 amount, bool exactIn, bytes memory instructionsArgs) private returns (uint256) {
        ISwapVM.Order memory order = _buildOrder(program);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(MAKER_PK, swapVM.hash(order));
        bytes memory takerData = TakerTraitsLib.build(TakerTraitsLib.Args({
            taker: address(0),
            isExactIn: exactIn,
            shouldUnwrapWeth: false,
            isStrictThresholdAmount: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: true,
            allowPartialFill: false,
            usePermit2: false,
            threshold: "",
            to: address(0),
            deadline: 0,
            hasPreTransferInCallback: false,
            hasPreTransferOutCallback: false,
            preTransferInHookData: "",
            postTransferInHookData: "",
            preTransferOutHookData: "",
            postTransferOutHookData: "",
            preTransferInCallbackData: "",
            preTransferOutCallbackData: "",
            instructionsArgs: instructionsArgs,
            signature: abi.encodePacked(r, s, v)
        }));

        swapVM.swap(order, amount, takerData);
        return uint256(vm.lastCallGas().gasTotalUsed);
    }
}
