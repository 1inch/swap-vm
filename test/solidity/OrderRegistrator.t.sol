// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Aqua } from "@1inch/aqua/contracts/Aqua.sol";
import { IAqua } from "@1inch/aqua/contracts/interfaces/IAqua.sol";

import { TokenMock } from "@1inch/solidity-utils/contracts/mocks/TokenMock.sol";

import { Test } from "forge-std/Test.sol";

import { EIP8141ClaimRegistry, EIP8141SignatureVerifier } from "../../contracts/extensions/EIP8141SignatureVerifier.sol";
import { OrderRegistrator } from "../../contracts/extensions/OrderRegistrator.sol";
import { OrderRegistratorLib } from "../../contracts/extensions/OrderRegistrator.sol";
import { AquaSettle } from "../../contracts/instructions/settle/AquaSettle.sol";
import { SimpleSettle } from "../../contracts/instructions/settle/SimpleSettle.sol";
import { SettleLib } from "../../contracts/libs/SettleLib.sol";

import { ISwapVM } from "../../contracts/interfaces/ISwapVM.sol";

import { DeployCode, SwapVMRouter, TraitsHelper } from "./helpers/SwapVMTestSetup.sol";

import { ERC1271MakerMock } from "./mocks/ERC1271MakerMock.sol";

contract OrderRegistratorTest is Test {
    uint256 private constant _MAKER_PRIVATE_KEY = 0x1234;
    uint256 private constant _ANNOUNCED_AT = 1_234_567;

    Aqua public aqua;
    SwapVMRouter public swapVM;
    TraitsHelper internal orders;
    TokenMock public tokenA;
    TokenMock public tokenB;
    address public maker;

    function setUp() public {
        aqua = new Aqua();
        orders = DeployCode.TraitsHelper();
        swapVM = DeployCode.LimitSwapVMRouter(address(aqua), address(0), address(this), "SwapVM", "1.0.0");

        tokenA = new TokenMock("Token A", "TKA");
        tokenB = new TokenMock("Token B", "TKB");
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);

        maker = vm.addr(_MAKER_PRIVATE_KEY);
    }

    function test_AnnouncedAtDefaultsToZero() public view {
        assertEq(swapVM.announcedAt(bytes32(uint256(1))), 0);
    }

    function test_RegisterSignedOrder() public {
        ISwapVM.Order memory order = _buildOrder(maker, false);
        bytes32 orderHash = swapVM.hash(order);
        bytes memory signature = _sign(orderHash);
        vm.warp(_ANNOUNCED_AT);

        vm.expectEmit(false, false, false, true, address(swapVM));
        emit OrderRegistrator.OrderRegistered(order, signature);

        swapVM.registerOrder(order, signature);

        assertEq(swapVM.announcedAt(orderHash), _ANNOUNCED_AT);
    }

    function test_RegisterOrderWithClaim() public {
        ISwapVM.Order memory order = _buildOrder(maker, false);
        bytes32 orderHash = swapVM.hash(order);
        bytes32 verifier = bytes32(uint256(1));
        bytes memory key = abi.encodePacked(uint64(0), bytes32(uint256(42)));
        bytes4 tag = bytes4(keccak256("EIP8141Signature(bytes32 verifier, uint8 offset, bytes pubkey))"));
        bytes memory signature = abi.encodePacked(tag, verifier, uint8(8), key);
        EIP8141ClaimRegistry registry = EIP8141SignatureVerifier(address(swapVM)).claimVerifier();
        vm.prank(maker);
        registry.authorizeConfig(verifier, 8, key);
        vm.mockCall(
            vm.computeCreateAddress(address(registry), 1),
            abi.encodePacked(verifier, uint8(40), uint8(40), key, uint64(0), orderHash),
            abi.encode(true)
        );
        vm.warp(_ANNOUNCED_AT);
        swapVM.registerOrder(order, signature);
        assertEq(swapVM.announcedAt(orderHash), _ANNOUNCED_AT);
    }

    function test_RegisterSignedOrderWithERC1271Signature() public {
        address contractMaker = address(new ERC1271MakerMock());
        ISwapVM.Order memory order = _buildOrder(contractMaker, false);
        bytes32 orderHash = swapVM.hash(order);
        bytes memory signature = hex"deadbeef";
        vm.warp(_ANNOUNCED_AT);

        swapVM.registerOrder(order, signature);

        assertEq(swapVM.announcedAt(orderHash), _ANNOUNCED_AT);
    }

    function test_RevertIfSignatureIsInvalid() public {
        ISwapVM.Order memory order = _buildOrder(maker, false);
        bytes32 orderHash = swapVM.hash(order);
        bytes memory signature = hex"deadbeef";

        vm.expectRevert(abi.encodeWithSelector(
            SettleLib.BadSignature.selector,
            maker,
            orderHash,
            signature
        ));
        swapVM.registerOrder(order, signature);

        assertEq(swapVM.announcedAt(orderHash), 0);
    }

    function test_RevertIfOrderIsAlreadyRegistered() public {
        ISwapVM.Order memory order = _buildOrder(maker, false);
        bytes32 orderHash = swapVM.hash(order);
        bytes memory signature = _sign(orderHash);
        swapVM.registerOrder(order, signature);

        vm.expectRevert(abi.encodeWithSelector(OrderRegistratorLib.OrderAlreadyRegistered.selector, orderHash));
        swapVM.registerOrder(order, signature);
    }

    function test_RegisterActiveAquaOrder() public {
        swapVM = DeployCode.AquaSwapVMRouter(address(aqua), address(0), address(this), "SwapVM", "1.0.0");
        ISwapVM.Order memory order = _buildOrder(maker, true);
        bytes32 orderHash = swapVM.hash(order);
        _ship(order);
        vm.warp(_ANNOUNCED_AT);

        vm.expectEmit(false, false, false, true, address(swapVM));
        emit OrderRegistrator.OrderRegistered(order, "");

        swapVM.registerOrder(order, "");

        assertEq(swapVM.announcedAt(orderHash), _ANNOUNCED_AT);
    }

    function test_RevertIfAquaOrderIsNotActive() public {
        swapVM = DeployCode.AquaSwapVMRouter(address(aqua), address(0), address(this), "SwapVM", "1.0.0");
        ISwapVM.Order memory order = _buildOrder(maker, true);
        bytes32 orderHash = swapVM.hash(order);

        vm.expectRevert(abi.encodeWithSelector(
            IAqua.SafeBalancesForTokenNotInActiveStrategy.selector,
            maker,
            address(swapVM),
            orderHash,
            address(tokenA)
        ));
        swapVM.registerOrder(order, "");

        assertEq(swapVM.announcedAt(orderHash), 0);
    }

    function _buildOrder(address orderMaker, bool useAqua) private view returns (ISwapVM.Order memory) {
        return orders.MakerTraitsLibBuild(TraitsHelper.MakerTraitsLibArgs({
            maker: orderMaker,
            tokenA: address(tokenA),
            tokenB: address(tokenB),
            shouldUnwrapWeth: false,
            useAquaInsteadOfSignature: useAqua,
            usePermit2: false,
            allowZeroAmountIn: false,
            receiver: address(0),
            program: useAqua ? AquaSettle.build() : SimpleSettle.build()
        }));
    }

    function _sign(bytes32 orderHash) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_MAKER_PRIVATE_KEY, orderHash);
        return abi.encodePacked(r, s, v);
    }

    function _ship(ISwapVM.Order memory order) private {
        address[] memory tokens = new address[](2);
        tokens[0] = address(tokenA);
        tokens[1] = address(tokenB);

        uint256[] memory amounts = new uint256[](2);

        vm.prank(maker);
        assertEq(aqua.ship(address(swapVM), abi.encode(order), tokens, amounts), swapVM.hash(order));
    }
}
