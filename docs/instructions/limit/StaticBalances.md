# StaticBalances

[Source](../../../contracts/instructions/limit/StaticBalances.sol)

`StaticBalances` loads the same two balances on every quote and swap.

### Encoding

`[uint256 balanceA, uint256 balanceB]`

`balanceA`: quantity of the lower-address token for the entire order, in that token's units.

`balanceB`: quantity of the higher-address token for the entire order, in that token's units.

### Use case

A maker placing a limit order can specify how much X to sell and how much Y to ask for in return.

### Example

The maker offers **`300 X` for `100 Y`** with no fees. X has the lower address and 6 decimals; Y has 18 decimals.

To buy X from the maker, the taker sets `isAToB` to false. `StaticBalances` initializes `balanceIn` to `100e18` and `balanceOut` to `300e6`. If the taker sets `isAToB` to true for the reverse direction, `balanceIn` is `300e6` and `balanceOut` is `100e18`.

### Composition and order

Place `StaticBalances` before price adjustments (`DutchAuction`, `PiecewiseLinearSurcharge`, `BaseFeeAdjuster`, `OraclePriceAdjuster`, `FillGridAdjuster`), fill invalidators (`InvalidateTokenIn`, `InvalidateTokenOut`) and pricing (`LimitSwap`, `LimitSwapFullAmount`).

Use fill invalidators to track order fulfilment: `InvalidateTokenOut` to subtract what the maker has sold, `InvalidateTokenIn` to subtract what the maker has bought, or `InvalidateBit` for a one-time order.

### Limitations

`StaticBalances` does not record fills. To prevent overfilling, include a fill invalidator (`InvalidateTokenIn`, `InvalidateTokenOut` or `InvalidateBit`) in the program.

`StaticBalances` does not restrict the swap direction. Use an amount-setting opcode (`LimitSwap` or `LimitSwapFullAmount`) to enforce the maker's intended direction.
