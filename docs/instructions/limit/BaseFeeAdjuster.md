# BaseFeeAdjuster

[Source](../../../contracts/instructions/limit/BaseFeeAdjuster.sol)

`BaseFeeAdjuster` gives the taker a better price when the block base fee rises above the maker’s baseline. It refunds at most the existing surcharge by changing the order price, not by transferring ETH.

```text
refund = min(surcharge, max(block.basefee - baseGasPrice, 0) * gasAmount * ethPrice / 1e18)
```

### Encoding

`[uint8 adjustIn, uint64 baseGasPrice, uint96 ethPrice, uint24 gasAmount]`

`adjustIn`: high bit of the first byte. Set it to lower the input balance by the refund; clear it to raise the output balance instead. Both modes subtract the refund from `surcharge`.

`baseGasPrice`: baseline block base fee in wei per unit of gas. At or below it, the price does not change.

`ethPrice`: price of one ETH in base units of the adjusted token. For `2000 X per ETH` and an 18-decimal X, encode `2000e18`.

`gasAmount`: number of gas units used to calculate the refund.

### Use case

A maker can give up some auction premium to keep an order worth filling when gas is expensive. Once the refund consumes the entire premium, higher gas costs do not reduce the price further.

### Example

The order’s input balance includes a **`4 X` surcharge**. Set `adjustIn = true`, a baseline of `10 gwei`, `gasAmount = 100000`, and an ETH price of `2000 X per ETH`. These are independent full-fill quotes on the same order.

1. **At or below `10 gwei`.** The taker gets no refund and pays the full `4 X` premium.
2. **At `20 gwei`.** The excess gas cost is `(20 − 10) gwei × 100000 = 0.001 ETH`, worth `2 X`. The input balance drops by `2 X`, leaving `2 X` of premium.
3. **At `30 gwei` or higher.** The estimated excess cost is at least `4 X`. The refund is capped at `4 X`, so the taker pays the unsurcharged price.

### Composition and order

Run `BaseFeeAdjuster` after the surcharge it can refund and before [FillGridAdjuster](./FillGridAdjuster.md) if present. For cumulative fills, use `InvalidateTokenOut` with `adjustIn = true` or `InvalidateTokenIn` with `adjustIn = false`.

Before the token invalidator, the refund discounts the original order and each fill gets its proportional share. After the invalidator, it discounts the remaining order, capped by the remaining surcharge. A taker who fills that entire remainder gets the entire capped refund.

### Limitations

The calculation uses the current block’s base fee and the maker’s encoded ETH price and gas amount. It does not measure gas used or include priority fees. A later block can give a different quote. Use a single swap direction so the encoded price stays denominated in the surcharge token.
