# PiecewiseLinearSurcharge

[Source](../../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol)

`PiecewiseLinearSurcharge` lets a maker set a price premium at specific times. The premium moves linearly from one scheduled percentage to the next. Before the schedule starts and after it ends, the nearest endpoint’s percentage applies.

### Encoding

`[uint8 adjustIn, uint40 timestamp, uint24 scales[0], (uint16 durations[i], uint24 scales[i + 1]) repeated]`

`adjustIn`: high bit of the first byte. Set it to raise the input balance for a fixed output; clear it to lower the output balance for a fixed input. Both modes add the change in balance to `surcharge`.

`timestamp`: start time in Unix seconds. If the high bit is set, the lower 39 bits are a delay in seconds from the order’s announcement instead.

`scales`: unsigned percentages encoded with `1 << 23` equal to 100%. Encode the starting scale first, then each interval’s ending scale after its duration. Scales may rise, fall or stay flat.

`durations`: lengths of successive intervals in seconds, not timestamps measured from the start. The builder accepts 1 to 49 intervals and exactly one more scale than duration. A zero-duration interval takes no elapsed time.

### Use case

A maker can start a sale at a premium, cut it quickly during the first minute, then give takers longer to fill at prices closer to the limit. The final scale can be zero so the unsurcharged limit price remains available once the auction ends.

### Example

The maker offers **`100 Y` for `1600 X`** before surcharge. Set `adjustIn = true` and encode durations `[60, 120]` with scales `[1 << 21, 1 << 20, 0]`: 25% at the start, 12.5% after 60 seconds and zero after 180 seconds. Each quote buys the full `100 Y` from the same unfilled order, with no other adjustments.

1. **At or before the start.** The 25% premium adds `400 X`; the taker pays `2000 X`.
2. **At 30 seconds.** Halfway through the first interval the premium is 18.75%. It adds `300 X`, for a total of `1900 X`.
3. **At 60 seconds.** The first interval ends at 12.5%. The taker pays `1600 + 200 = 1800 X`.
4. **At 120 seconds.** Halfway through the second interval the premium is 6.25%. It adds `100 X`, for a total of `1700 X`.
5. **At or after 180 seconds.** The premium is zero and the taker pays `1600 X`.

With `adjustIn = false`, the maker buys a fixed input instead. To apply the same price premium, the opcode subtracts `balanceOut × scale / ((1 << 23) + scale)` from the output balance, rounded down. A 25% price premium therefore means offering 20% less output, not 25% less.

### Composition and order

Run `PiecewiseLinearSurcharge` after loading balances and before opcodes that adjust the resulting surcharge, such as [OraclePriceAdjuster](./OraclePriceAdjuster.md) or [BaseFeeAdjuster](./BaseFeeAdjuster.md). For cumulative fills, follow it with `InvalidateTokenOut` for `adjustIn = true` or `InvalidateTokenIn` for `false`. The invalidator then caps the unchanged side and scales the surcharge to the remaining order before pricing.

### Limitations

The schedule sets a price, not a trading window: a taker can fill before the start or after the end unless another instruction prevents it. The price uses the block timestamp at execution, which can differ from the quote.

For a relative start, if the order has no recorded announcement, the current block time stands in for it. A quote does not save that time; a successful swap that resolves it does.
