# LimitSwap

[Source](../../../contracts/instructions/limit/LimitSwap.sol)

## LimitSwap

`LimitSwap` lets a taker fill all or part of an order at the rate given by the current balances (`balanceOut / balanceIn`).

### Encoding

`[uint8 direction]`

`direction`: high bit of the byte. Set it (`0x80`) if the taker pays the lower-address token or clear it (`0x00`) if the taker pays the higher-address token. A request in the opposite direction reverts.

### Use case

A maker can offer a single-direction swap at a specified rate and allow partial fills.

### Example

The maker offers **`200 Y` for `100 X`** with no fees.

1. **Sell `50 X`.** The taker receives `floor(50 × 200 / 100) = 100 Y`.
2. **Buy `30 Y`.** The taker pays `ceil(30 × 100 / 200) = 15 X`.

### Composition and order

Place `LimitSwap` after balances are available (`StaticBalances`), any prior fills have been subtracted (`InvalidateTokenIn` or `InvalidateTokenOut`) and any price adjustments have been applied.

### Limitations

`LimitSwap` does not record fills. If the program reloads the original balances without subtracting prior fills, the entire lot is available again on the next swap.

## LimitSwapFullAmount

`LimitSwapFullAmount` exchanges the entire input balance for the entire output balance.

### Encoding

`[uint8 direction]`

`direction`: high bit of the byte. Set it (`0x80`) if the taker pays the lower-address token or clear it (`0x00`) if the taker pays the higher-address token. A request in the opposite direction reverts.

### Use case

A maker can offer a single-direction swap at a specified rate and require the taker to fill the entire order.

### Example

The maker offers **`200 Y` for `100 X`** with no fees.

1. **Request `50 Y`.** The request reverts because it would leave `150 Y` unsold.
2. **Request `200 Y`.** The taker buys all `200 Y` for `100 X`.

### Composition and order

Place `LimitSwapFullAmount` after balances are available (`StaticBalances`) and after any price adjustments.

### Limitations

`LimitSwapFullAmount` uses the balances available at the time of pricing. It does not record fills or prevent the same order from being filled again. Consider employing `InvalidateBit` for one-time orders.
