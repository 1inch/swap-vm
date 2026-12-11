# FeeProtocolSurplus

[Source](../../../contracts/instructions/mixin/FeeProtocolSurplus.sol)

`FeeProtocolSurplus` sets the maker's expected proceeds or cost for the filled share of a one-directional order. [FeeProtocol](./FeeProtocol.md) uses that estimate at settlement: receivers share only the extra input the maker earns on a sale or the output the maker saves on a purchase.

### Encoding

`[uint8 isTokenIn, uint128 estimated]`

`isTokenIn`: `0x80` for a maker sale (fees in `tokenIn`), `0x00` for a maker purchase (fees in `tokenOut`). Only bit 7 carries the flag. Choose the same side in `FeeProtocol`.

`estimated`: the maker's expected receipt in base units of `tokenIn`, or expected spend in base units of `tokenOut`, for the whole order. This is an amount, not a price per token or the amount expected for the remaining balance.

### Use case

A maker wants to pay a partner only for the part of a sale that beats an agreed price. If a taker buys two fifths of the offered tokens, the benchmark is two fifths of the maker's expected proceeds. A fill at or below that benchmark incurs no surplus fee.

### Example

Compare two unfilled orders. In both, one receiver charges a 2% flat fee and takes 25% of any improvement. The taker pays X and receives Y.

- **Maker sells Y.** The maker expects **`200 X` for `100 Y`**. The taker buys exactly `40 Y`, for which the current price is `100 X` before fees. Expected proceeds for this fill are `200 × 40 / 100 = 80 X`. The improvement is `20 X`, so the receiver gets `5 X` of surplus plus `2 X` flat. The taker pays `102 X` gross, the maker receives `95 X` net and `60 Y` remain to sell.
- **Maker buys X.** The maker expects to spend **`220 Y` for `100 X`**. The taker sells `50 X`; the current price gives `102 Y` gross, of which `2 Y` is the flat fee on `100 Y` net. Expected spend is `220 × 50 / 100 = 110 Y`. The maker saved `110 − 102 = 8 Y` before the surplus fee, so the receiver takes another `2 Y`. The maker receives `50 X` and spends `104 Y`: `100 Y` to the taker and `4 Y` to the receiver. Another `50 X` remain to buy.

### Composition and order

Start with `StaticBalances → FeeProtocol → FeeProtocolSurplus`. For a maker sale, follow with `InvalidateTokenOut → LimitSwap`; for a maker purchase, use `InvalidateTokenIn → LimitSwap`. A whole-order price schedule such as `PiecewiseLinearSurcharge` goes before the invalidator. `FeeProtocolSurplus` reads the whole-order balance before the invalidator subtracts previous fills. When pricing returns, it scales the estimate by the actual fill, not the amount requested.

On a sale, the estimate is `ceil(estimated × amountOut / balanceOut)`; on a purchase it is `floor(estimated × amountIn / balanceIn)`. Settlement compares this with the maker's receipt after removing the flat input fee, or the gross output cost before deducting the flat output fee. The surplus fee comes out of the maker's improvement, not the taker's quoted amount.

### Limitations

The estimate is a fee benchmark, not an enforced minimum receipt or maximum spend. A zero whole-order balance on the side used as the divisor makes pricing revert. Use one estimate per executed path; a second instance writes the same register on return.

`DynamicBalances` does not account for payments out of surplus. Use `FeeProtocolSurplus` with one-directional limit orders, not reinvesting AMMs.
