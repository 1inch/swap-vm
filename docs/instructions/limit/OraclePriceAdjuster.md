# OraclePriceAdjuster

[Source](../../../contracts/instructions/limit/OraclePriceAdjuster.sol)

`OraclePriceAdjuster` pins the auction curve to the current oracle price without changing the maker's limit.

### Encoding

`[uint8 adjustIn, uint160 marketValue, uint8 decimalsConfig, (uint24 feedConfig, address oracle)[N]]`

`adjustIn`: high bit of the first byte. Set it (`0x80`) to adjust `balanceIn` for a fixed sale or clear it (`0x00`) to adjust `balanceOut` for a fixed purchase.

`marketValue`: nonzero reference value of the entire quantity the maker sells or buys. When `adjustIn` is true, encode the value of `balanceOut` in the input token's units. When `adjustIn` is false, encode the value of `balanceIn` in the output token's units.

`decimalsConfig`: encodes the signed exponent that scales the exchange rate by `10 ** exponent`. Start with `tokenIn.decimals() - tokenOut.decimals()`. For each feed, add `oracle.decimals()` if `isDenominator` is true or subtract it if false. Encode the absolute value of the result in the low seven bits. Set the high bit for a positive result or clear it for a negative result.

`feedConfig`: encode the maximum acceptable age of the feed's answer in seconds (`maxStaleness`) in the high 23 bits. Set the low bit (`isDenominator`) for `tokenOut per tokenIn`, `intermediary per tokenIn` or `tokenOut per intermediary` feeds. Leave it clear for `tokenIn per tokenOut`, `intermediary per tokenOut` or `tokenIn per intermediary` feeds.

`oracle`: address of a feed that implements `latestRoundData()`. Use one feed for a direct or inverse rate, or two feeds to derive the rate through an intermediate currency.

### Use case

The market price can change between the time a maker prepares an order and the start of the auction. A multisig may take time to collect enough signatures, or the auction may start only when a condition is met.

If the market price rises, the maker risks selling below market as soon as the auction starts. If it falls, the asking price may stay too high for takers to fill the order. `OraclePriceAdjuster` shifts the auction curve by the difference between the current oracle value of the fixed quantity and its value at the moment of encoding.

In a time-weighted average price (TWAP) strategy, the maker can sign a batch of orders at once. Each order uses the current oracle price when its turn comes.

![Pinning auction to oracle price](../../assets/oracle-price-adjuster-usecase.svg)

### Example

The maker offers **`100 Y` for at least `1200 X`**. When the maker prepares the order, the oracle price is `13 X per Y`, so `marketValue` is `1300 X`. The initial surcharge is `300 X`, bringing the asking price to `1500 X`.

The auction starts when the multisig collects enough signatures and announces the order. Compare opening quotes for all `100 Y` at different oracle prices:

1. **At `14 X per Y`.** The oracle values `100 Y` at `1400 X`, up `100 X` from the reference. The taker pays `1500 + 100 = 1600 X`.
2. **At `12 X per Y`.** The oracle values `100 Y` at `1200 X`, down `100 X` from the reference. The taker pays `1500 - 100 = 1400 X`.
3. **At `9 X per Y`.** The drop is `400 X`, but the surcharge is only `300 X`. The taker pays the maker's minimum of `1200 X`, not `1100 X`.

### Composition and order

Place `OraclePriceAdjuster` after balances are available (`StaticBalances`) and after the surcharge is added (`PiecewiseLinearSurcharge`, `DutchAuction`) so the adjustment can reduce that surcharge.

Place `OraclePriceAdjuster` before pricing (`LimitSwap` or `LimitSwapFullAmount`). Set `adjustIn` to the same value in all price adjustment opcodes.

For multiple fills, place `OraclePriceAdjuster` before the fill invalidator (`InvalidateTokenOut` when `adjustIn` is true, `InvalidateTokenIn` when `adjustIn` is false). Both the current oracle value and `marketValue` must refer to the full order quantity.

### Limitations

The feed rate and `marketValue` are specific to one swap direction. `OraclePriceAdjuster` does not restrict the swap direction. Use an amount-setting opcode (`LimitSwap` or `LimitSwapFullAmount`) to enforce the maker's intended direction.
