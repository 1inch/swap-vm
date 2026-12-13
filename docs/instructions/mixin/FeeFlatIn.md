# FeeFlatIn

[Source](../../../contracts/instructions/mixin/FeeFlatIn.sol)

`FeeFlatIn` lets the maker keep a percentage of the taker’s input as a fee. The taker pays the full amount, but only the input left after the fee buys output.

### Encoding

`[uint24 feeBps]`

`feeBps`: maker’s share of the gross input, where `1e7` means 100%.

### Use case

AMM liquidity providers earn fees on swap volume by keeping a percentage of each taker’s input.

`FeeFlatIn` supports automatic reinvestment, so the fee becomes part of the liquidity available for the next swap.

### Example

A pool starts with **`99 X` and `200 Y`** and charges a 1% input fee. X has the lower address. The program is `DynamicBalances(99 X, 200 Y) → FeeFlatIn(100000) → XYCSwap`. Compare two ways to request the same swap:

1. **Sell `100 X`.** The maker keeps `1 X` as a fee. The curve prices the remaining `99 X` and returns `99 × 200 / (99 + 99) = 100 Y`.
2. **Buy `100 Y`.** The curve needs `100 × 99 / (200 − 100) = 99 X`. Including the fee, the taker pays `99 / 0.99 = 100 X`.

In either case, the maker receives `100 X` in one transfer and pays `100 Y`. The recorded reserves become `199 X` and `100 Y`, including the `1 X` fee.

### Composition and order

Place `FeeFlatIn` before the pricing curve (`XYCSwap`, `XYCConcentrateSwap` or `PeggedSwap`) so the curve prices only the input left after the maker’s fee. It is not reasonable to include it in single-direction orders.

Place `DynamicBalances` before `FeeFlatIn` so it records the full input and reinvests the fee when pricing returns. Aqua also credits the maker’s fee to the position.

If the order also pays protocol fees, place `FeeProtocol` before `FeeFlatIn`. Charge both fees in `tokenIn`. Both rates apply to the input credited to the pool, which includes the maker’s fee but excludes the protocol fee.

### Limitations

`FeeFlatIn` is incompatible with protocol fees in `tokenOut`.
