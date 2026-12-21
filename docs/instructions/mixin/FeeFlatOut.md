# FeeFlatOut

[Source](../../../contracts/instructions/mixin/FeeFlatOut.sol)

`FeeFlatOut` lets the maker keep a percentage of the output calculated by the pricing curve. The taker receives the rest.

### Encoding

`[uint24 feeBps]`

`feeBps`: maker's share of the gross output, where `1e7` means 100%.

### Use case

AMM liquidity providers earn fees on swap volume by keeping a percentage of each swap's gross output.

`FeeFlatOut` does not support automatic fee reinvestment. Reinvesting the fee can give a taker more output from several smaller swaps than from a single swap with the same total input.

### Example

The pool starts with **`100 X` and `200 Y`** and charges a 1% output fee. X has the lower address. The program is `FeeFlatOut(100000) → DynamicBalances(100 X, 200 Y) → XYCSwap`. Compare two ways to request the same swap:

1. **Sell `100 X`.** The curve returns `100 × 200 / (100 + 100) = 100 Y`. The maker keeps `1 Y` and sends the taker `99 Y`.
2. **Buy `99 Y`.** To cover the fee, the curve must price `99 / 0.99 = 100 Y`. The taker pays `100 × 100 / (200 − 100) = 100 X`.

In either case, the maker sends `99 Y` and receives `100 X`, but the pool records the full `100 Y` as sold. Post-swap reserves: `200 X` and `100 Y`. The maker keeps `1 Y` outside the pool.

### Composition and order

Place `FeeFlatOut` before the pricing curve (`XYCSwap`, `XYCConcentrateSwap` or `PeggedSwap`) so it deducts the maker's fee from the output the curve returns. It is not reasonable to include it in single-direction orders.

Place `FeeFlatOut` before `DynamicBalances` so the pool records the gross output before the maker deducts the fee.

If the order also pays protocol fees in `tokenOut`, place `FeeFlatOut` before `FeeProtocol`. Both rates apply to the output the taker receives plus the maker's fee, excluding the protocol fee.

If the order pays protocol fees in `tokenIn`, `FeeFlatOut` and `FeeProtocol` can appear in either order. The protocol fee applies to the input credited to the pool. The maker's fee applies to the gross output.

### Limitations

`FeeFlatOut` is incompatible with Aqua because Aqua automatically reinvests the retained output in the position.

`FeeFlatOut` is an experimental opcode. Its behavior must be thoroughly investigated and programs that use it must be tested before it can be included in production routers.
