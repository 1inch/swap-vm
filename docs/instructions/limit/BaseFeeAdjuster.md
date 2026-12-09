# BaseFeeAdjuster

[Source](../../../contracts/instructions/limit/BaseFeeAdjuster.sol)

`BaseFeeAdjuster` reduces the maker's surcharge by the estimated extra gas cost when the block base fee exceeds the maker's baseline.

### Encoding

`[uint8 adjustIn, uint64 baseGasPrice, uint96 ethPrice, uint24 gasAmount]`

`adjustIn`: high bit of the first byte. Set it (`0x80`) to subtract the refund from `balanceIn` for a fixed sale or clear it (`0x00`) to add the refund to `balanceOut` for a fixed purchase.

`baseGasPrice`: baseline block base fee in wei per unit of gas.

`ethPrice`: price of one ETH in `tokenIn` units when `adjustIn` is true or `tokenOut` units when `adjustIn` is false.

`gasAmount`: maker's estimate of the gas units needed to fill the order.

### Use case

A rise in the block base fee can make a fill unprofitable for a resolver. The extra gas cost shifts the order's effective fill price curve away from the intended Dutch auction curve, making it harder for the resolver to compete.

`BaseFeeAdjuster` adjusts the swap rate to preserve the intended fill price curve.

![Base fee adjuster vs Gas spikes](../../assets/base-fee-adjuster-usecase.svg)

### Example

The maker offers **`100 Y` for at least `90 X`**. The maker sets a baseline of `10 gwei`, estimates `100000` gas per fill and values one ETH at `2000 X`.

Compare quotes for all `100 Y` at different block base fees while the auction surcharge is `10 X`:

1. **At or below `10 gwei`.** The taker pays `100 X`.
2. **At `20 gwei`.** The estimated extra cost is `(20 − 10) gwei × 100000 = 0.001 ETH`, worth `2 X`. The taker pays `98 X`.
3. **At `60 gwei` or higher.** The refund consumes the entire `10 X` surcharge. The taker pays the maker's minimum of `90 X`.

### Composition and order

Place `BaseFeeAdjuster` after the surcharge is added (`DutchAuction`, `PiecewiseLinearSurcharge` or `OraclePriceAdjuster`) and before pricing (`LimitSwap` or `LimitSwapFullAmount`).

Set `adjustIn` to the same value in all price adjustment opcodes.

For multiple fills, place `BaseFeeAdjuster` before the fill invalidator (`InvalidateTokenOut` when `adjustIn` is true, `InvalidateTokenIn` when `adjustIn` is false).

### Limitations

The refund is spread over the full order. For a partial fill, the taker receives only a proportional share of the refund.

Reversing the swap direction changes which token `ethPrice` must be quoted in. `BaseFeeAdjuster` does not restrict the swap direction. Use an amount-setting opcode (`LimitSwap` or `LimitSwapFullAmount`) to enforce the maker's intended direction.
