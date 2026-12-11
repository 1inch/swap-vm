# LimitSwap

[Source](../../../contracts/instructions/limit/LimitSwap.sol)

Both opcodes price one swap direction.

## LimitSwap

`LimitSwap` lets a taker fill part of an order at a fixed rate: `balanceOut / balanceIn` output units per input unit.

### Encoding

`[uint8 direction]`

`direction`: high bit of the byte. Set it for lower-address token in and higher-address token out (`0x80`); clear it for the reverse (`0x00`). The builder derives the bit from the two token addresses. A request in the opposite direction reverts.

### Use case

Let takers choose how much of a lot to buy while keeping the same price per token.

### Example

The maker offers **`8 Y` for `12 X`** with no fees. X has the lower address, so the direction byte is `0x80`. Both tokens are indivisible to make rounding visible. Each request below starts with the same unfilled order.

1. **Sell `5 X`.** The taker receives `floor(5 × 8 / 12) = 3 Y`.
2. **Buy exactly `3 Y`.** The taker pays `ceil(3 × 12 / 8) = 5 X`.
3. **Request `10 Y`.** Only `8 Y` are available. With the taker’s `allowPartialFill` flag set, the taker receives `8 Y` for `12 X`; without it, the router rejects the fill.

### Composition and order

Place `LimitSwap` last, after the balance source, price adjustments, and any fee or invalidation wrappers. A [token invalidator](./InvalidateToken.md) supplies the remaining balances rather than the original order size.

### Limitations

`LimitSwap` does not record a fill. With static balances and no invalidator, the original quantities are available again on the next swap. The router rejects zero output, including a partial fill that rounds down to zero. A zero-input fill is rejected unless the maker sets `allowZeroAmountIn`.

## LimitSwapFullAmount

`LimitSwapFullAmount` returns the full `balanceIn` and `balanceOut` if the taker’s requested amount covers the corresponding balance. A smaller request reverts.

### Encoding

`[uint8 direction]`

`direction`: high bit of the byte. Set it for lower-address token in and higher-address token out (`0x80`); clear it for the reverse (`0x00`). A request in the opposite direction reverts.

### Use case

Offer a lot that cannot be split. A taker can buy the entire lot or leave it available for someone else.

### Example

The maker offers **`8 Y` for `12 X`** with no fees. A request to buy `3 Y` reverts because it would leave `5 Y` unsold. A request for `8 Y` succeeds at `12 X`. A request for `10 Y` still fills only `8 Y` and therefore needs the taker’s `allowPartialFill` flag.

### Composition and order

Place `LimitSwapFullAmount` last, after the balance source, price adjustments, and any fee or invalidation wrappers. Use [InvalidateBit](./InvalidateBit.md) before the curve if the whole lot may trade only once.

### Limitations

The full-amount check applies to the balances the curve receives. It does not record that the lot has traded. With static balances and no invalidator, the same full fill can execute again.
