# OraclePriceAdjuster

[Source](../../../contracts/instructions/limit/OraclePriceAdjuster.sol)

`OraclePriceAdjuster` adjusts a limit order by the difference between the current oracle value and the maker’s reference value. The adjustment can increase the maker’s premium or reduce it to zero.

### Encoding

`[uint8 adjustIn, uint160 marketValue, uint8 decimalsConfig, (uint24 feedConfig, address oracle)[N]]`

`adjustIn`: high bit of the first byte. Set it for a maker sell order to adjust the input paid for a fixed output. Clear it for a maker buy order to adjust the output offered for a fixed input.

`marketValue`: nonzero reference value of the entire quantity the maker sells or buys. When `adjustIn` is true, encode the value of `balanceOut` in the input token’s units. When `adjustIn` is false, encode the value of `balanceIn` in the output token’s units.

`decimalsConfig`: the low seven bits encode an exponent from 0 to 77. The high bit selects whether to multiply the numerator (set) or denominator (clear) by `10 ** exponent`. The builder uses the token and feed decimals to express the rate in units of `tokenIn` per unit of `tokenOut`.

`feedConfig`: packs the maximum answer age in seconds (`maxStaleness`, up to `0x7fffff`) in the high 23 bits. Set the low bit (`isDenominator`) to divide by the answer; clear it to multiply by the answer.

`oracle`: address of a feed that implements `latestRoundData()`. Use one feed for a direct or inverse rate, or two feeds to derive a rate. For example, divide the USD price of Y by the USD price of X to get X per Y.

### Use case

A maker selling Y for X can ask for more X if Y appreciates before the fill. If Y falls, the maker can give up the premium while keeping the original minimum price.

### Example

The maker sells **`10 Y` for at least `100 X`**. A `10 X` auction premium brings the asking price to `110 X`. The maker sets `adjustIn` to true and `marketValue` to `100 X`. Compare quotes for all `10 Y` as the feed changes:

1. **At `8 X per Y`.** The feed values `10 Y` at `80 X`. The drop is `20 X`, but the premium is only `10 X`. The taker pays `100 X`.
2. **At `10 X per Y`.** The feed values `10 Y` at the reference `100 X`. The surcharge stays at `10 X`, so the taker pays `110 X`.
3. **At `12 X per Y`.** The feed values `10 Y` at `120 X`, up `20 X` from the reference. The surcharge grows to `30 X`, so the taker pays `130 X`.

For a sale, the VM rounds `balanceOut × rate` up. For a purchase, it rounds `balanceIn / rate` down. If the purchase now costs less than the reference, the VM reduces `balanceOut` by the saving, down to zero. If it costs more, the VM restores at most the output previously withheld as a premium.

### Composition and order

Place `OraclePriceAdjuster` after loading balances and applying any auction premium. Compare the full order with `marketValue` before `InvalidateTokenOut` subtracts prior sales or `InvalidateTokenIn` subtracts prior purchases.

Apply any gas refund to the updated premium. Calculate any extra charge for a small fill from the remaining balances and premium immediately before pricing.

### Limitations

Quotes and swaps revert if a feed returns a nonpositive answer, a future `updatedAt` or an answer older than `maxStaleness`. The answer can change between quote and swap.

Use a single swap direction. The VM does not check the feed’s pair, decimals or round ID. Products of feed answers and decimal scale factors must fit in 256 bits.
