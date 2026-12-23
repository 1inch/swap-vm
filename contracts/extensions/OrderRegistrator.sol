// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

import { ISwapVM } from "../interfaces/ISwapVM.sol";

import { StorageSlots } from "../libs/StorageSlots.sol";

library OrderRegistratorLib {
    /// @dev Order already known
    error OrderAlreadyRegistered(bytes32 orderHash);

    struct Storage {
        mapping(bytes32 orderHash => uint256) announcedAt;
    }

    function store() internal pure returns (Storage storage $) {
        bytes32 slot = StorageSlots.OrderRegistrator;
        assembly ("memory-safe") { $.slot := slot }
    }

    /// @dev Announce new order, revert if already known
    function announce(bytes32 orderHash) internal {
        Storage storage $ = OrderRegistratorLib.store();

        require($.announcedAt[orderHash] == 0, OrderAlreadyRegistered(orderHash));
        $.announcedAt[orderHash] = block.timestamp;
    }

    /// @dev Order announcement time, lazy-initialized
    function announcedAt(bytes32 orderHash, bool isStaticContext) internal returns (uint40 ts) {
        Storage storage $ = OrderRegistratorLib.store();

        ts = uint40($.announcedAt[orderHash]);
        if (ts == 0) {
            ts = uint40(block.timestamp);
            if (!isStaticContext) $.announcedAt[orderHash] = block.timestamp;
        }
    }
}

abstract contract OrderRegistrator {
    /// @dev Emitted when an order is registered.
    event OrderRegistered(ISwapVM.Order order, bytes signature);

    function announcedAt(bytes32 orderHash) external view returns (uint256) {
        OrderRegistratorLib.Storage storage $ = OrderRegistratorLib.store();
        return $.announcedAt[orderHash];
    }

    /// @notice Unique hash of an order, each router hashes the orders it settles
    function hash(ISwapVM.Order calldata) public virtual view returns (bytes32);

    /// @dev Override in the router: reverts unless the maker authorized the order the way the router's orders are, by
    ///   signature or by shipping the strategy to Aqua
    function _authorizeOrder(ISwapVM.Order calldata order, bytes32 orderHash, bytes calldata signature) internal view virtual;

    function registerOrder(ISwapVM.Order calldata order, bytes calldata signature) external {
        bytes32 orderHash = hash(order);
        _authorizeOrder(order, orderHash, signature);
        OrderRegistratorLib.announce(orderHash);
        emit OrderRegistered(order, signature);
    }
}
