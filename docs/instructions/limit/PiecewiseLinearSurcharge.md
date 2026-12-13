# PiecewiseLinearSurcharge

[Source](../../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol)

`PiecewiseLinearSurcharge` changes the maker’s premium linearly between scheduled percentages. The first percentage applies before the schedule starts and the last one applies after it ends.

### Encoding

`[uint8 adjustIn, uint40 timestamp, uint24 initialScale, (uint16 duration, uint24 endScale)[N]]`

`adjustIn`: high bit of the first byte. Set it to raise the input balance for a fixed output; clear it to lower the output balance for a fixed input. Both modes add the change in balance to `surcharge`.

`timestamp`: Unix timestamp in seconds. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order’s on-chain announcement.

`initialScale`, `endScale`: premium at the start of the schedule and at the end of each interval. `1 << 23` means 100%. The premium may rise, fall or stay flat.

`duration`: length of one interval in seconds. For `N` intervals, supply `N` durations and `N + 1` scales. The instruction fits 1 to 49 intervals. A zero duration adds no delay.

### Use case

A maker can cut the premium quickly during the first minute of a sale, then lower it more slowly until the price reaches the maker’s limit.

### Example

The maker offers **`100 Y` for `1600 X`** before the premium. The program includes `PiecewiseLinearSurcharge(true, start, [60, 120], [1 << 21, 1 << 20, 0])`. Compare quotes for all `100 Y`:

1. **At or before the start.** The 25% premium adds `400 X`; the taker pays `2000 X`.
2. **At 30 seconds.** Halfway through the first interval the premium is 18.75%. It adds `300 X`, for a total of `1900 X`.
3. **At 60 seconds.** The first interval ends at 12.5%. The taker pays `1600 + 200 = 1800 X`.
4. **At 120 seconds.** Halfway through the second interval the premium is 6.25%. It adds `100 X`, for a total of `1700 X`.
5. **At or after 180 seconds.** The premium is zero and the taker pays `1600 X`.

When `adjustIn` is false, the maker buys a fixed `1600 X` instead. The VM subtracts `balanceOut × scale / ((1 << 23) + scale)` from the output balance, rounding the deduction down. At a 25% premium the maker pays `80 Y`, or 20% less than the original `100 Y`.

### Composition and order

Place `PiecewiseLinearSurcharge` after loading the original balances. Apply any change in market value to the scheduled premium before reducing it to cover extra gas costs.

For multiple fills, use `InvalidateTokenOut` to subtract prior sales when `adjustIn` is true or `InvalidateTokenIn` to subtract prior purchases when `adjustIn` is false. Both scale the premium to the remaining quantity before pricing.

### Limitations

The schedule does not restrict when takers can fill the order. A swap in a later block can have a different price from the quote.

For a relative start, the VM uses the current block time if the order has not yet been announced. The first successful swap that runs the schedule records that time. A quote does not.
