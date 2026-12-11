// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Aqua } from "@1inch/aqua/contracts/Aqua.sol";

import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { PatchSwapRegisters, PrintFee, PrintFreeMemoryPointer, PrintGasLeft, PrintSwapQuery, PrintSwapRegisters, PrintVM } from "../../contracts/instructions/common/Debug.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";

import { TakerTraitsLib } from "../../contracts/libs/traits/TakerTraits.sol";
import { SwapRegisters } from "../../contracts/libs/vm/VM.sol";

import { DeployCode, SwapVMRouterDebug, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";

import { FeeBuilders } from "./utils/FeeBuilders.sol";

contract DebugTest is Test {
    SwapVMRouterDebug public swapVM;
    TraitsHelper internal orders;
    TokenMock public tokenA;
    TokenMock public tokenB;

    address public maker;
    uint256 public makerPK = 0x1234;
    address public taker;

    uint256 constant AMOUNT = 1e18;

    function setUp() public {
        maker = vm.addr(makerPK);
        taker = address(this);
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.SwapVMRouterDebug(address(new Aqua()), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token I", "TKI");
        tokenB = new TokenMock("Token J", "TKJ");
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);

        tokenA.mint(taker, AMOUNT);
        tokenB.mint(maker, AMOUNT);

        tokenA.approve(address(swapVM), type(uint256).max);
        vm.prank(maker);
        tokenB.approve(address(swapVM), type(uint256).max);
    }

    function test_DebugOpcodes() public {
        bytes memory bytecode = bytes.concat(
            PatchSwapRegisters.build(SwapRegisters({
                balanceIn: 123e18,
                balanceOut: 98e18,
                amountIn: AMOUNT,
                amountOut: AMOUNT,
                surcharge: 17e18
            })),
            PrintSwapRegisters.build(),
            PrintSwapQuery.build(),
            PrintVM.build(),
            PrintFreeMemoryPointer.build(),
            PrintGasLeft.build(),
            PrintFee.build(),
            FeeBuilders.protocolSurplusIn(0.4e7, address(this), 123e18)
        );

        ISwapVM.Order memory order = _createOrder(bytecode);
        bytes memory takerData = _signAndPackTakerData(order);

        (uint256 amountIn, uint256 amountOut,) = swapVM.swap(order, AMOUNT, takerData);

        assertEq(amountIn, AMOUNT);
        assertEq(amountOut, AMOUNT);
        assertEq(tokenB.balanceOf(taker), AMOUNT);
        assertEq(tokenA.balanceOf(maker), AMOUNT);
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

    function _signAndPackTakerData(ISwapVM.Order memory order) private view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(makerPK, swapVM.hash(order));

        return TakerTraitsLib.build(TakerTraitsLib.Args({
            taker: address(0),
            isExactIn: true,
            shouldUnwrapWeth: false,
            isStrictThresholdAmount: false,
            isFirstTransferFromTaker: false,
            useTransferFromAndAquaPush: false,
            isAToB: true,
            allowPartialFill: false,
            usePermit2: false,
            threshold: "",
            to: address(this),
            deadline: 0,
            hasPreTransferInCallback: false,
            hasPreTransferOutCallback: false,
            preTransferInHookData: "",
            postTransferInHookData: "",
            preTransferOutHookData: "",
            postTransferOutHookData: "",
            preTransferInCallbackData: "",
            preTransferOutCallbackData: "",
            instructionsArgs: "param pam",
            signature: abi.encodePacked(r, s, v)
        }));
    }
}
