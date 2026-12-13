# BaseFeeAdjuster

[Source](../../../contracts/instructions/limit/BaseFeeAdjuster.sol)

`BaseFeeAdjuster` reduces the maker’s surcharge when the block base fee exceeds the maker’s baseline. The taker pays less input or receives more output. No ETH changes hands as part of the refund.

```text
refund = min(surcharge, max(block.basefee - baseGasPrice, 0) * gasAmount * ethPrice / 1e18)
```

### Encoding

`[uint8 adjustIn, uint64 baseGasPrice, uint96 ethPrice, uint24 gasAmount]`

`adjustIn`: high bit of the first byte. Set it to subtract the refund from `balanceIn` or clear it to add the refund to `balanceOut`. Both modes subtract the refund from `surcharge`.

`baseGasPrice`: baseline block base fee in wei per unit of gas. At or below it, the price does not change.

`ethPrice`: price of one ETH in the adjusted token’s units. For `2000 X per ETH` and an 18-decimal X, encode `2000e18`.

`gasAmount`: maker’s estimate of the gas units needed to fill the order.

### Use case

A maker can cover part of a taker’s extra gas cost without selling below the order’s limit price.

### Example

The maker offers **`100 Y` for `100 X`** plus a `4 X` auction premium. The maker sets `adjustIn` to true, the baseline to `10 gwei`, `gasAmount` to `100000` and the ETH price to `2000 X per ETH`. Compare quotes for all `100 Y`:

1. **At or below `10 gwei`.** The taker pays `104 X`.
2. **At `20 gwei`.** The estimated extra cost is `(20 − 10) gwei × 100000 = 0.001 ETH`, worth `2 X`. The taker pays `102 X`.
3. **At `30 gwei` or higher.** The refund reaches the `4 X` cap. The taker pays `100 X`.

### Composition and order

Place `BaseFeeAdjuster` after the auction and any oracle adjustment. Calculate any premium for small fills from the surcharge left after the refund.

For multiple fills, use `InvalidateTokenOut` to subtract prior sales when `adjustIn` is true or `InvalidateTokenIn` to subtract prior purchases when `adjustIn` is false.

Suppose half the order remains at `20 gwei`. If the refund applies to the original order, the remaining `50 Y` cost `102 / 2 = 51 X`. If it applies after subtracting prior fills, the same `50 Y` get the full refund and cost `52 − 2 = 50 X`.

### Limitations

The refund uses the block’s base fee, not the gas actually used or the taker’s priority fee. The base fee can change between quote and swap. Use a single swap direction so `ethPrice` stays denominated in the surcharge token.
