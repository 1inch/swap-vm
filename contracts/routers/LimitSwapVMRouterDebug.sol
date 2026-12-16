// SPDX-License-Identifier: LicenseRef-Degensoft-SwapVM-1.1
pragma solidity 0.8.30;

/// @custom:license-url https://github.com/1inch/swap-vm/blob/main/LICENSES/SwapVM-1.1.txt
/// @custom:copyright © 2025 Degensoft Ltd

import { Simulator } from "@1inch/solidity-utils/contracts/mixins/Simulator.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";
import { EIP712 } from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import { Rescuable } from "@1inch/solidity-utils/contracts/mixins/Rescuable.sol";
import { PermitAndCall } from "@1inch/solidity-utils/contracts/mixins/PermitAndCall.sol";
import { OnlyWethReceiver } from "@1inch/solidity-utils/contracts/mixins/OnlyWethReceiver.sol";

import { ISwapVM } from "../interfaces/ISwapVM.sol";
import { Context } from "../libs/VM.sol";
import { TakerTraits } from "../libs/TakerTraits.sol";
import { SettleLib } from "../libs/SettleLib.sol";
import { SwapVM } from "../SwapVM.sol";
import { OrderRegistrator } from "../extensions/OrderRegistrator.sol";
import { LimitOpcodes } from "../opcodes/LimitOpcodes.sol";
import { LimitOpcodesDebug } from "../opcodes/LimitOpcodesDebug.sol";

contract LimitSwapVMRouterDebug is
    Simulator,
    EIP712,
    Rescuable,
    PermitAndCall,
    OnlyWethReceiver,
    OrderRegistrator,
    Pausable,
    SwapVM,
    LimitOpcodesDebug
{
    /// @notice EIP-712 typehash for Order struct
    bytes32 public constant ORDER_TYPEHASH = keccak256(
        "Order("
            "address maker,"
            "uint256 traits,"
            "bytes data"
        ")"
    );

    /// @notice Deploy router with the WETH address
    /// @param weth Address of WETH token for unwrapping support
    /// @param owner Address of the owner of the router. Only owner can rescue funds.
    /// @param name EIP-712 domain name
    /// @param version EIP-712 domain version
    constructor(address weth, address owner, string memory name, string memory version) EIP712(name, version) OnlyWethReceiver(weth) LimitOpcodes(weth) Rescuable(owner) { }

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

    /// @notice Hash of an order, makers sign it: EIP-712 under the router's domain
    function hash(ISwapVM.Order calldata order) public view override(SwapVM, OrderRegistrator) returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(ORDER_TYPEHASH, order.maker, order.traits, keccak256(order.data))));
    }

    // /// @dev Settles the swap by the settlement the program starts with
    // function _settle(Context memory ctx, ISwapVM.Order calldata order, TakerTraits takerTraits, bytes calldata takerData, uint256 settleOpcode, bytes calldata settleArgs) internal override {
    //     _runSettlement(ctx, order, takerTraits, takerData, settleOpcode, settleArgs);
    // }

    /// @dev Dispatches the settlement the program starts with to its handler
    function _settle(Context memory ctx) internal override {
        _runSettlement(ctx);
    }

    /// @dev The maker signs its orders
    function _authorizeOrder(ISwapVM.Order calldata order, bytes32 orderHash, bytes calldata signature) internal view override {
        SettleLib.checkSignature(order.maker, orderHash, signature);
    }
}
