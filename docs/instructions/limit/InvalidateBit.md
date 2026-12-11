# InvalidateBit

[Source](../../../contracts/instructions/limit/InvalidateBit.sol)

`InvalidateBit` limits an order to one successful fill. The swap sets a bit in the maker's bitmap, closing any other order from that maker that uses the same bit on the same router.

### Encoding

`[uint32 bitIndex]`

`bitIndex`: index in the maker's bitmap. `bitIndex >> 8` selects the 256-bit slot; the low eight bits select the bit within it.

### Use case

A maker can sign two alternative offers for the same tokens without committing to fill both. Give the offers the same index so that taking either one closes both. Give independent offers different indices.

### Example

The maker offers **`50 Y` for `100 X`** with no fees, and signs a second order at a different price. Both use `InvalidateBit(257)` on the same router. Slot 1 starts at zero.

1. **Quote both offers.** Both quotes can succeed. Index 257 selects bit 1 in slot 1, but a quote only checks it; the slot still reads `0`.
2. **Buy `10 Y` from the first offer.** `LimitSwap` prices the fill at `20 X`. The swap succeeds and the slot becomes `0b10`. The unfilled `40 Y` can no longer be bought under this offer.
3. **Try the second offer.** Even though none of it has traded, its quote and swap now revert. A different maker's bit 257 is unaffected.

### Composition and order

Place `InvalidateBit` before the pricing instructions on every path that should consume the bit. It needs no balances: it runs the rest of the program first, then checks the bit and sets it on a swap. A pricing or settlement failure leaves the bit unchanged.

Pair it with `LimitSwapFullAmount` to sell the entire lot in one fill. To leave a remainder available for later fills, use a [token invalidator](./InvalidateToken.md) instead of `InvalidateBit`.

### Limitations

A set bit cannot be cleared. The maker can cancel offers before they trade by calling `invalidateBit(bitIndex)` or set several bits in one slot with `invalidateBits(slotIndex, mask)`. To read the slot, use `bitInvalidators(maker, slotIndex)`.

Do not use the same bit twice on one execution path: a quote can pass while the bit is clear, but on a swap the inner instruction sets it and the outer check reverts.
