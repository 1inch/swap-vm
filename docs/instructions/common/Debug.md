# Debug

[Source](../../../contracts/instructions/common/Debug.sol)

These opcodes are available only on the debug routers. The print instructions write to the debug console, not to the return data of a quote.

## PrintSwapRegisters

`PrintSwapRegisters` prints the current values of `balanceIn`, `balanceOut`, `amountIn`, `amountOut`, and `surcharge`.

## PrintSwapQuery

`PrintSwapQuery` prints the order hash, maker, taker, `tokenIn`, `tokenOut`, and `isExactIn`.

## PrintVM

`PrintVM` prints the static-context flag, the next instruction’s byte offset, the full program bytes, and the remaining taker arguments.

## PrintFee

`PrintFee` runs the rest of the program, then prints the fee token side, total flat rate and amount, surplus estimate, receiver count, and each receiver’s address, flat rate, and surplus share.

## PrintFreeMemoryPointer

`PrintFreeMemoryPointer` prints the address stored at `0x40`, Solidity’s free-memory pointer.

## PrintGasLeft

`PrintGasLeft` prints how much gas remains when the instruction runs.

## PatchSwapRegisters

`PatchSwapRegisters` replaces all five swap registers with the supplied values.

`[uint256 balanceIn, uint256 balanceOut, uint256 amountIn, uint256 amountOut, uint256 surcharge]`
