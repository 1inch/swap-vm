// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity ^0.8.27 || 0.9.0;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2026 Degensoft Ltd

/// @notice Precomputed ERC-7201 storage slots for stateful opcodes
library StorageSlots {
    // keccak256(abi.encode(uint256(keccak256("1inch.storage.DynamicBalances")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant DynamicBalances = 0x8a1457da782097e15d27dcace1e32c93a3c7def4809b9d7cbb5d279d9ef42e00;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.Decay")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant Decay = 0xdf4f9c8efeebb7ae953e0582cac77e36d5fcfec17c74962aa184e543e3701900;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.InvalidateBit")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant InvalidateBit = 0x7fecc769dbd392886fe3a80cbebbd95af52350f470aa49fde0e0bc4a4d01b900;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.InvalidateTokenIn")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant InvalidateTokenIn = 0xdec8baa2d3dc86177e0434fffbc83f7b9c94be3640a9bc75a6216af7c1874a00;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.InvalidateTokenOut")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant InvalidateTokenOut = 0x3c2634352eb2315e2005a08709d3df3f3b85b4a68fc7225cebee8d3fcbf55900;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.ValidateSeriesEpoch")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant ValidateSeriesEpoch = 0xf6109436226f9396495ee71ea3d10edae6e620df596c3feca8428935dd6b1400;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.OrderRegistrator")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant OrderRegistrator = 0xcd310f011fbe8494e2da7b8d46edf2a916879067826771fce3db46ac5f392b00;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.ReentrancyProtection")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant ReentrancyProtection = 0x03a2030a0fbb7d3de99a996d1fe23009e208aa9697d586bf858670a5ba596d00;

    // keccak256(abi.encode(uint256(keccak256("1inch.storage.Exclusive")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant Exclusive = 0xa3f5005faea46b0c1c702a2eff08f8e140b46f81d34bc477877e4b12835cf000;
}
