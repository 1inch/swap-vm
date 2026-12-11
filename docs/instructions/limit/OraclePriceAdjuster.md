# OraclePriceAdjuster

[Source](../../../contracts/instructions/limit/OraclePriceAdjuster.sol)

`OraclePriceAdjuster` moves a one-directional limit order’s price by the change in its market value since the maker priced it. A move in the maker’s favor increases the surcharge. A move in the taker’s favor can refund the existing surcharge, but cannot take the order past its unsurcharged limit.

### Encoding

`[uint8 adjustIn, uint160 marketValue, uint8 decimalsConfig, (uint24 feedConfig, address oracle) × 1 or 2]`

`adjustIn`: high bit of the first byte. Set it for a maker sell order to adjust the input paid for a fixed output. Clear it for a maker buy order to adjust the output offered for a fixed input.

`marketValue`: nonzero reference value of the **whole fixed balance**, not a unit price. For `adjustIn = true`, encode the value of `balanceOut` in input-token base units. For `false`, encode the value of `balanceIn` in output-token base units.

`decimalsConfig`: packs the decimal exponent in the low seven bits. The high bit selects whether to multiply the numerator (set) or denominator (clear) by `10 ** exponent`. The builder derives this byte from the supplied token and feed decimals so the ratio is input base units per output base unit. It rejects exponents above 77.

`feedConfig`: packs the maximum answer age in seconds (`maxStaleness`, up to `0x7fffff`) in the high 23 bits. Set the low bit (`isDenominator`) to divide by the answer; clear it to multiply by the answer.

`oracle`: address of the feed providing `latestRoundData()`. Supply one feed for a direct or inverse rate, or two to combine their answers into the rate for the pair.

### Use case

A maker selling Y for X wants to collect more X if Y appreciates before the fill. If Y falls, the maker is willing to give up the premium, but still wants the original minimum for Y. Using a reference value lets the order follow the *change* in the feed without making the feed itself the execution price.

### Example

The maker sells **`10 Y` for at least `100 X`**. The initial surcharge is `10 X`, so the whole order starts at `110 X`. Set `adjustIn = true`, `marketValue = 100 X` in X base units, and use one numerator feed in X per Y. These are independent full-fill quotes with no other adjustments.

1. **At `8` or `9 X per Y`.** The feed values `10 Y` at `80 X` or `90 X`. The drop from the reference is `20 X` or `10 X`, but only `10 X` can be refunded. Either way the surcharge falls to zero and the taker pays `100 X`.
2. **At `10 X per Y`.** The feed values `10 Y` at the reference `100 X`. The surcharge stays at `10 X`, so the taker pays `110 X`.
3. **At `12 X per Y`.** The feed values `10 Y` at `120 X`, up `20 X` from the reference. The surcharge grows to `30 X`, so the taker pays `130 X`.

For `adjustIn = true`, the oracle value is `balanceOut × rate`, rounded up. For `false`, it is `balanceIn / rate`, rounded down. In the latter mode, a value below the reference reduces `balanceOut` by the difference, down to zero, and adds that reduction to `surcharge`. A value above the reference restores output only up to the existing surcharge.

### Composition and order

Run `OraclePriceAdjuster` after loading balances and applying any auction surcharge. Place it before `InvalidateTokenOut` for `adjustIn = true` or `InvalidateTokenIn` for `false`: the reference describes the original order, not the remainder after a partial fill. Apply any [gas refund](./BaseFeeAdjuster.md) after the oracle adjustment and any [fill grid](./FillGridAdjuster.md) just before the pricing curve.

### Limitations

A nonpositive answer, a future `updatedAt`, or an answer older than the feed’s `maxStaleness` makes the quote or swap revert. The opcode does not verify round IDs, feed decimals or which pair the feed measures. The answer can change between quote and execution. Multiplying feed answers and decimal scale factors reverts if the product exceeds 256 bits.
