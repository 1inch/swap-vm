# DutchAuction

[Source](../../../contracts/instructions/limit/DutchAuction.sol)

`DutchAuction` starts an order above the maker’s limit price. The price falls by a fixed percentage each second until it reaches the limit.

### Encoding

`[uint8 adjustIn, uint40 start, uint64 decay, uint24 surchargeBps]`

`adjustIn`: high bit of the first byte. Set it to ask for more input for a fixed sale or clear it to offer less output for a fixed purchase.

`start`: Unix timestamp in seconds. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order’s on-chain announcement.

`decay`: fraction of the previous second’s price retained, scaled by `1e18`. The builder accepts `0 <= decay < 1e18`.

`surchargeBps`: initial maker premium, where `1e7` is 100%. The multiplier starts at `1 + surchargeBps / 1e7`. After `elapsed` seconds it is `(1 + surchargeBps / 1e7) × (decay / 1e18)^elapsed`.

### Use case

A maker selling Y for X can ask early takers for a premium and leave the order open at the minimum price if no one takes it during the auction.

### Example

The maker offers **`240 Y` for at least `100 X`**. The program is `StaticBalances(100 X, 240 Y) → DutchAuction(true, start, 0.75e18, 6000000) → InvalidateTokenOut → LimitSwap(true)`. X has the lower address. Compare quotes for `60 Y` while the order is unfilled:

1. **At the start.** The whole order costs `100 × 1.6 = 160 X`, including `60 X` of surcharge. A quarter of the order costs the taker `40 X`.
2. **One second later.** The multiplier is `1.6 × 0.75 = 1.2`. The surcharge is now `20 X`, so the taker pays `120 / 4 = 30 X`.
3. **Two seconds later.** The multiplier is `0.9`. The auction adds no surcharge and leaves the input balance at `100 X`. The taker pays `25 X`.

When `adjustIn` is false, the maker buys a fixed `100 X` instead. The maker pays `240 / 1.6 = 150 Y` at the start and `200 Y` one second later. After two seconds the price settles at `240 Y` for `100 X`.

### Composition and order

Place `DutchAuction` after loading the original balances. For a sale, charge fees in X and use `InvalidateTokenOut` to subtract the Y already sold. For a purchase, charge fees in Y and use `InvalidateTokenIn` to subtract the X already bought.

Subtract prior fills after the auction so the adjusted balance and surcharge scale to the unfilled fraction. `LimitSwap` then prices the fill at the ratio of the remaining balances.

### Limitations

Quotes and swaps revert before `start`. For a relative start with a positive delay, announce the order on-chain first. Neither a quote nor a reverted swap records the announcement.

The auction rounds the adjusted input down or the adjusted output up. A very small premium may therefore have no effect.
