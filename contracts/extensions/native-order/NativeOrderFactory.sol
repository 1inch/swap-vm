// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { Clones } from "@openzeppelin/contracts/proxy/Clones.sol";

import { IERC20, IWETH } from "@1inch/solidity-utils/contracts/libraries/SafeERC20.sol";
import { Rescuable } from "@1inch/solidity-utils/contracts/mixins/Rescuable.sol";

import { MakerTraits } from "../../libs/traits/MakerTraits.sol";

import { EIP712SwapVM } from "../EIP712SwapVM.sol";

import { NativeOrderEscrow } from "./NativeOrderEscrow.sol";
import { NativeOrder, NativeOrderLib } from "./NativeOrderLib.sol";

/// @dev Factory for deploying and funding NativeOrderEscrow contracts
contract NativeOrderFactory is EIP712SwapVM, Rescuable {
    using Clones for address;

    event NativeOrderCreated(address maker, bytes32 orderHash, address clone, uint256 value, NativeOrder saltParams);

    error OrderReceiverShouldBeValid(address receiver);
    error NativeOrderUnsupportedFeatures();
    error ExpirationInPast();

    address public immutable IMPLEMENTATION;

    constructor(address swapVM, IWETH weth, IERC20 accessToken, uint256 cancelGasRefund, uint256 cancelRewardLimit, uint24 cancelDelay)
        EIP712SwapVM(swapVM)
        Rescuable(msg.sender)
    {
        IMPLEMENTATION = address(new NativeOrderEscrow(swapVM, weth, accessToken, cancelGasRefund, cancelRewardLimit, cancelDelay));
    }

    /// @dev The order is a signed order of the escrow: its program starts with SimpleSettle to the seller as the
    ///   receiver and without Permit2, as the escrow signs through ERC-1271 and pays WETH by `transferFrom`, and its sell
    ///   token is WETH. The factory sees only `dataHash` and cannot check that, the maker builds the order so
    function create(MakerTraits traits, bytes32 dataHash, uint40 expiration) external payable returns (address escrow) {
        require(expiration > block.timestamp, ExpirationInPast());

        NativeOrder memory nativeOrder = NativeOrderLib.encode(msg.sender, traits, dataHash, expiration);

        escrow = IMPLEMENTATION.cloneDeterministic(nativeOrder.saltMemory());
        NativeOrderEscrow(payable(escrow)).depositAndApprove{ value: msg.value }();

        bytes32 orderHash = _hashOrder(escrow, traits, dataHash);
        emit NativeOrderCreated(msg.sender, orderHash, escrow, msg.value, nativeOrder);
    }

    /// @dev Returns the deployed or predicted escrow address for the specified order parameters
    function addressOfEscrow(NativeOrder calldata order) external view returns (address) {
        return IMPLEMENTATION.predictDeterministicAddress(order.salt());
    }
}
