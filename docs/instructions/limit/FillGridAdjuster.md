# FillGridAdjuster

[Source](../../../contracts/instructions/limit/FillGridAdjuster.sol)

`FillGridAdjuster` lets a maker charge a higher unit price for a small fill than for a large one. It uses the existing surcharge to set the extra premium. A full fill pays the original price, including the existing surcharge, with no grid premium.

### Encoding

`[uint8 adjustIn, (uint24 fillBps, uint24 adjustBps) repeated]`

`adjustIn`: high bit of the first byte. Set it to raise `balanceIn` or clear it to lower `balanceOut`. The change in the selected balance is added to `surcharge`.

`fillBps`: fraction of the remaining fixed side at a grid point: output for a maker sell order (`adjustIn = true`), input for a maker buy order (`false`). `1e7` means 100%. Encode 1 to 42 points, starting at zero and increasing strictly. The full-fill point `(1e7, 0)` is implicit; do not encode it.

`adjustBps`: adjustment at that point, relative to the existing surcharge, with `1e7` meaning 100%. Values cannot exceed `1e7` or increase from one point to the next. The builder also checks the spacing between points so the corresponding trade amounts stay ordered.

### Use case

A maker who prefers to sell the remaining order in one fill can quote smaller fills at a premium. With `adjustIn = true`, the extra premium applies to the whole input balance. It sets the unit price; it is not a flat fee paid by the taker.

### Example

The order offers **`1000 Y` for `1100 X`**, including an existing `100 X` surcharge. Both tokens have 18 decimals. Set `adjustIn = true` and encode `(0%, 100%)` and `(50%, 50%)`. Each point below uses the same starting balances.

1. **At `0 X` requested.** The extra premium is `100 X`, so the grid starts at a pricing balance of `1200 X`. No tokens change hands at this endpoint.
2. **Sell `575 X`.** At the 50% fill point the extra premium is `50 X`, giving a pricing balance of `1150 X`. The taker gets `575 × 1000 / 1150 = 500 Y`. Of the `575 X` paid, `25 X` comes from the grid premium: half of `50 X`.
3. **Sell `1100 X`.** The taker receives all `1000 Y`. The grid adds nothing, so only the original `100 X` surcharge is included in the price.

Between these points, the extra input balance is linear in the requested input. With exact output instead, the opcode solves for the input balance that buys the requested output at that same price curve. With `adjustIn = false`, the opcode interpolates the reciprocal of the output balance rather than reducing output linearly.

### Composition and order

Run `FillGridAdjuster` after all other surcharge adjustments. If fills are tracked cumulatively, place it after `InvalidateTokenOut` for `adjustIn = true` or `InvalidateTokenIn` for `adjustIn = false`. Put [LimitSwap](./LimitSwap.md) next so the grid sees the final remaining balances and prices the amount the taker requested.

### Limitations

The grid has no effect without an existing surcharge, or when the requested amount covers the remaining balance on the taker’s specified side. With `adjustIn = true`, rounding at very small exact-output amounts can make one more base unit of output cost slightly less input. Execution rejects any amount, balance or surcharge that does not fit in 224 bits.
