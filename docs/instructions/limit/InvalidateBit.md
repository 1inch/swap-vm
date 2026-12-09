# InvalidateBit

[Source](../../../contracts/instructions/limit/InvalidateBit.sol)

`InvalidateBit` closes an order after its first successful swap. The swap also closes every order that shares the same bit, maker and router.

### Encoding

`[uint32 bitIndex]`

`bitIndex`: index in the maker's bitmap.

### Use case

`InvalidateBit` is a cheap invalidator for orders that must be filled in full.

A maker can offer the same tokens to two different takers and accept whichever offer fills first. Use the same bit for both offers.

### Example

The maker offers the same **`100 X`** to Alice for **`50 Y`** and to Bob for **`20 Z`**. Both orders use `InvalidateBit(1)` on the same router.

1. **Alice buys `100 X` for `50 Y`.** The swap sets bit `1`, invalidating both orders.
2. **Bob requests a quote to buy `100 X` for `20 Z`.** The quote reverts with `InvalidateBitAlreadySet`.

### Composition and order

Place `InvalidateBit` before pricing on every path that should consume the bit.

### Limitations

`LimitSwap` allows partial fills, but `InvalidateBit` closes the order even if the taker buys only part of the lot. To sell the entire lot in one fill, use `LimitSwapFullAmount`.
