# FillGridAdjuster

[Source](../../../contracts/instructions/limit/FillGridAdjuster.sol)

`FillGridAdjuster` adds a premium for taking only part of the remaining order. A taker who fills the entire remainder pays the existing surcharge but no extra premium.

### Encoding

`[uint8 adjustIn, (uint24 fillBps, uint24 adjustBps)[N]]`

`adjustIn`: high bit of the first byte. Set it to raise `balanceIn` or clear it to lower `balanceOut`. The change in the selected balance is added to `surcharge`.

`fillBps`: fraction of the remaining quantity the maker sells when `adjustIn` is true or buys when `adjustIn` is false. `1e7` means 100%. Encode 1 to 42 points, starting at zero and increasing strictly. The VM supplies the final point `(1e7, 0)`.

`adjustBps`: extra premium at that point as a fraction of the existing surcharge. Values start at or below `1e7` (100%) and may stay flat or decrease. The builder rejects points spaced too closely for the chosen adjustments.

### Use case

A maker who wants to sell a large lot can offer a lower price per token to a taker willing to buy the whole lot.

### Example

The maker offers **`1000 Y` for `1100 X`**, including a `100 X` surcharge. `FillGridAdjuster(true, [0, 5000000], [10000000, 5000000])` adds up to another `100 X` to the input balance. Compare quotes from the same starting balances:

1. **Buy `500 Y`.** At the 50% point, the grid adds half the surcharge to the input balance, bringing it to `1150 X`. The taker pays `1150 × 500 / 1000 = 575 X`, including `25 X` of extra premium.
2. **Buy `1000 Y`.** The grid adds nothing. The taker pays `1100 X`, or `550 X` per `500 Y`.

Between points, the input balance varies linearly with the amount the taker pays. For an exact output, the VM solves for the payment on that same curve. When `adjustIn` is false, the reciprocal of the output balance varies linearly instead.

### Composition and order

Apply all other price adjustments first. Use `InvalidateTokenOut` to subtract prior sales or `InvalidateTokenIn` to subtract prior purchases before calculating the fill percentage. `LimitSwap` then prices the fill using the adjusted balances.

For example, if `500 Y` have already sold, buying the last `500 Y` fills 100% of the remainder. The taker pays `550 X`, not `575 X`.

### Limitations

Without an existing surcharge, the grid has no effect. When `adjustIn` is true, rounding on very small fills can make a slightly larger output cost less input. The amounts, balances and surcharge must each fit in 224 bits.
