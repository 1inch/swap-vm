// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity 0.8.30;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Context } from "../libs/VM.sol";
import { Simulator } from "@1inch/solidity-utils/contracts/mixins/Simulator.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";
import { EIP712 } from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import { Rescuable } from "@1inch/solidity-utils/contracts/mixins/Rescuable.sol";
import { PermitAndCall } from "@1inch/solidity-utils/contracts/mixins/PermitAndCall.sol";
import { OnlyWethReceiver } from "@1inch/solidity-utils/contracts/mixins/OnlyWethReceiver.sol";

import { ISwapVM } from "../interfaces/ISwapVM.sol";
import { TakerTraits } from "../libs/TakerTraits.sol";
import { SettleLib } from "../libs/SettleLib.sol";
import { SwapVM } from "../SwapVM.sol";
import { MakerTraitsLib } from "../libs/MakerTraits.sol";
import { OrderRegistrator } from "../extensions/OrderRegistrator.sol";
import { Opcodes } from "../opcodes/Opcodes.sol";

/// @title SwapVMRouter
/// @notice Standard router with signature-based order execution and basic swap instructions
/// @dev Inherits SwapVM execution engine with Opcodes instruction set (XYC, Pegged, Fee, etc.)
contract SwapVMRouter is
    Simulator,
    EIP712,
    Rescuable,
    PermitAndCall,
    OnlyWethReceiver,
    OrderRegistrator,
    Pausable,
    SwapVM,
    Opcodes
{
    using MakerTraitsLib for ISwapVM.Order;

    /// @notice EIP-712 typehash for Order struct
    bytes32 public constant ORDER_TYPEHASH = keccak256(
        "Order("
            "address maker,"
            "uint256 traits,"
            "bytes data"
        ")"
    );

    /// @notice Deploy router with Aqua and WETH addresses
    /// @param aqua Address of Aqua protocol for balance management
    /// @param weth Address of WETH token for unwrapping support
    /// @param owner Address of the owner of the router. Only owner can rescue funds.
    /// @param name EIP-712 domain name
    /// @param version EIP-712 domain version
    constructor(address aqua, address weth, address owner, string memory name, string memory version) EIP712(name, version) OnlyWethReceiver(weth) Opcodes(aqua, weth) Rescuable(owner) { }

    /// @notice Pause swap execution
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resume swap execution
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Cast contract to ISwapVM interface for view-only operations
    /// @return Interface instance for static calls
    function asView() external view returns (ISwapVM) {
        return ISwapVM(address(this));
    }

    /// @notice Preview the swap amounts without moving funds, meant for a static call
    /// @param order The maker's order
    /// @param amount Input amount if the taker traits say exact in, output amount otherwise
    /// @param takerTraitsAndData Packed taker traits and taker data
    /// @return amountIn Computed input token amount
    /// @return amountOut Computed output token amount
    /// @return orderHash Hash of the order
    function quote(
        ISwapVM.Order calldata order,
        uint256 amount,
        bytes calldata takerTraitsAndData
    ) external whenNotPaused returns (uint256 amountIn, uint256 amountOut, bytes32 orderHash) {
        return _quote(order, amount, takerTraitsAndData);
    }

    /// @notice Execute a swap against the maker's order
    /// @param order The maker's order
    /// @param amount Input amount if the taker traits say exact in, output amount otherwise
    /// @param takerTraitsAndData Packed taker traits and taker data
    /// @return amountIn Computed input token amount
    /// @return amountOut Computed output token amount
    /// @return orderHash Hash of the order
    function swap(
        ISwapVM.Order calldata order,
        uint256 amount,
        bytes calldata takerTraitsAndData
    ) external payable whenNotPaused returns (uint256 amountIn, uint256 amountOut, bytes32 orderHash) {
        return _swap(order, amount, takerTraitsAndData);
    }

    /// @dev Dispatches an opcode to its handler for VM execution
    function _dispatch(Context memory ctx, uint256 opcode, bytes calldata args) internal override {
        _runOpcode(ctx, opcode, args);
    }

    /// @notice Hash of an order: Aqua orders start with AquaSettle, the rest are signed
    function hash(ISwapVM.Order calldata order) public view override(SwapVM, OrderRegistrator) returns (bytes32) {
        if (order.isAqua()) return keccak256(abi.encode(order));
        return _hashTypedDataV4(keccak256(abi.encode(ORDER_TYPEHASH, order.maker, order.traits, keccak256(order.data))));
    }

    /// @dev Dispatches the settlement the program starts with to its handler
    function _settle(Context memory ctx) internal override {
        _runSettlement(ctx);
    }

    /// @dev Aqua orders start with AquaSettle and are shipped to Aqua, the rest are signed
    function _authorizeOrder(ISwapVM.Order calldata order, bytes32 orderHash, bytes calldata signature) internal view override {
        if (order.isAqua()) {
            (address tokenA, address tokenB) = MakerTraitsLib.tokens(order.data);
            AQUA.safeBalances(order.maker, address(this), orderHash, tokenA, tokenB);
        } else {
            SettleLib.checkSignature(order.maker, orderHash, signature);
        }
    }
}
