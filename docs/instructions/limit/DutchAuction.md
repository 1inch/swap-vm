# DutchAuction

[Source](../../../contracts/instructions/limit/DutchAuction.sol)

`DutchAuction` starts a limit order at a premium and lets the taker's price fall back to the maker's limit. The maker chooses whether to ask for more input for a fixed sale or offer less output for a fixed purchase.

### Encoding

`[uint8 adjustIn, uint40 start, uint64 decay, uint24 surchargeBps]`

`adjustIn`: high bit of the first byte. Set it to raise `balanceIn` while keeping the maker's sale quantity fixed; clear it to lower `balanceOut` while keeping the maker's purchase quantity fixed.

`start`: Unix timestamp in seconds. If bit 39 is set, the low 39 bits are a delay in seconds from the order's announcement.

`decay`: fraction of the whole price multiplier retained per second, scaled by `1e18`. The builder accepts `0 <= decay < 1e18`.

`surchargeBps`: initial maker premium, where `1e7` is 100%. The multiplier starts at `1 + surchargeBps / 1e7`. After `elapsed` seconds it is `(1 + surchargeBps / 1e7) × (decay / 1e18)^elapsed`.

### Use case

A maker selling Y for X can ask early takers for a premium rather than immediately selling at the minimum acceptable price. Once the multiplier falls to one or below, takers can fill at the limit price. The order does not expire when the premium runs out.

### Example

The base terms are **`100 X` for `240 Y`**: X is the taker's input. The maker sells Y, so `adjustIn` is set. Compare three quotes for exactly `60 Y` on the same unfilled order, with `surchargeBps = 6000000` (60%), `decay = 0.75e18`, and no fees.

1. **At the start.** The whole order costs `100 × 1.6 = 160 X`, including `60 X` of surcharge. A quarter of the order costs the taker `40 X`.
2. **One second later.** The multiplier is `1.6 × 0.75 = 1.2`. The surcharge is now `20 X`, so the taker pays `120 / 4 = 30 X`.
3. **Two seconds later.** The multiplier is `0.9`. The auction adds no surcharge and leaves the input balance at `100 X`. The taker pays `25 X`.

On a maker buy order with the same base terms, `adjustIn` is clear and the maker buys `100 X` on a full fill. At the start the maker pays `240 / 1.6 = 150 Y`, or `90 Y` less than the base output. At one second the maker pays `200 Y`; from two seconds onward, `240 Y`. The surcharge measures the difference; it is not a transfer to a fee receiver.

### Composition and order

Load the whole-order balances before `DutchAuction`. For a maker sell order, apply input-side adjustments and fees and use `InvalidateTokenOut` to cap the Y sold. For a maker buy order, apply output-side adjustments and fees and use `InvalidateTokenIn` to cap the X bought. Place the [token invalidator](./InvalidateToken.md) after the auction so it scales the adjusted balance and surcharge to the remaining capacity, then price the fill with [LimitSwap](./LimitSwap.md).

### Limitations

Before the resolved start time, both quotes and swaps revert. For a positive delay from announcement, register the order first unless an earlier successful execution has already recorded the announcement. A quote cannot start the clock, and a reverted first fill rolls back its announcement.

The input adjustment rounds the multiplied balance down; the output adjustment rounds the divided balance up. A premium smaller than one base unit may have no effect.
