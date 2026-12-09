# FillGridAdjuster

[Source](../../../contracts/instructions/limit/FillGridAdjuster.sol)

`FillGridAdjuster` increases the maker's surcharge for partial fills. The maker specifies the increase at selected fill percentages. Between these points, the price per output token varies linearly with the amount of input the taker pays.

### Encoding

`[uint8 adjustIn, (uint24 fillBps, uint24 adjustBps)[N]]`

`adjustIn`: high bit of the first byte. Set it (`0x80`) to increase `balanceIn` for a fixed sale or clear it (`0x00`) to decrease `balanceOut` for a fixed purchase.

`fillBps`: fill size as a percentage of the remaining quantity (`balanceOut` when `adjustIn` is true, `balanceIn` when `adjustIn` is false), where `1e7` means 100%. The opcode supplies the `(1e7, 0)` endpoint.

`adjustBps`: percentage by which to increase the existing surcharge at that point. The maximum is `1e7` (100%). The percentage can stay the same or decrease as the fill size increases.

### Use case

The larger the swap, the harder it is to find enough liquidity at the best available price. A maker selling a large quantity in one swap often has to accept a lower price per token.

`FillGridAdjuster` lets the maker keep that lower price for the whole lot and charge more per token for smaller partial fills.

![Dutch auction curves by fill size](../../assets/fill-grid-adjuster-usecase.svg)

### Example

The maker offers **`1000 Y` for at least `1000 X`**. The current surcharge is 10%, so the asking price for all `1000 Y` is `1100 X`. The grid increases the surcharge by 50% when a taker buys half the remaining quantity.

Compare quotes at the same auction price:

1. **Buy all `1000 Y`.** The taker pays `1100 X`.
2. **Buy `500 Y` out of `1000 Y`.** The grid raises the surcharge on `500 Y` from `50 X` to `75 X`. The taker pays `500 + 75 = 575 X`.
3. **Buy the last `500 Y`.** The taker fills 100% of the remaining quantity, so the grid adds nothing. The taker pays `500 + 50 = 550 X`.

### Composition and order

Place `FillGridAdjuster` after all other price adjustments and before pricing (`LimitSwap`) so the grid uses the final surcharge. Set `adjustIn` to the same value in all price adjustment opcodes.

For multiple fills, place `FillGridAdjuster` after the fill invalidator (`InvalidateTokenOut` when `adjustIn` is true, `InvalidateTokenIn` when `adjustIn` is false) so the fill percentage reflects the remaining quantity and the grid does not block fulfilment when little of the order remains.

### Limitations

`FillGridAdjuster` does not restrict the swap direction. Use an amount-setting opcode (`LimitSwap` or `LimitSwapFullAmount`) to enforce the maker's intended direction.
