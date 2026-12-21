# PiecewiseLinearSurcharge

[Source](../../../contracts/instructions/limit/PiecewiseLinearSurcharge.sol)

`PiecewiseLinearSurcharge` adds a maker's surcharge which changes linearly between scheduled percentages.

### Encoding

`[uint8 adjustIn, uint40 timestamp, uint24 initialScale, (uint16 duration, uint24 endScale)[N]]`

`adjustIn`: high bit of the first byte. Set it (`0x80`) to multiply `balanceIn` by `1 + surcharge` for a fixed sale or clear it (`0x00`) to divide `balanceOut` by the same factor for a fixed purchase.

`timestamp`: Unix start timestamp in seconds. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order's on-chain announcement.

`initialScale`, `endScale`: the first interval starts at `initialScale`. Each `endScale` sets the surcharge at the end of that interval and the start of the next. `2 ** 23` means 100%.

`duration`: length of one interval in seconds. Use a zero duration to change the surcharge without adding time to the schedule.

### Use case

A maker may not know the current market price for the quantity they want to sell. If the limit price is too high, the order may remain unfilled until the market price rises. If it is too low, the maker may receive less than buyers are ready to pay.

A Dutch auction lets the maker discover the market price on-chain by gradually lowering the asking price. Arbitrageurs compete to fill the order as soon as it becomes profitable.

A maker can customize a Dutch auction by changing how quickly the surcharge falls or resetting it when the order opens to public fills.

![Piecewise Dutch auction curve](../../assets/piecewise-linear-surcharge-usecase.svg)

### Example

The maker offers **`100 Y` for at least `1000 X`**. X has the lower address. During the first minute, the two listed resolvers A and B compete to fill the order as the surcharge falls from 10% to 5%. For public fills, the surcharge starts at 8%, falls to 3% over the first minute and then to 0% over the next three minutes.

The program is `WhitelistSequential(start, auction, [A, B], [0, 60]) → <auction> → StaticBalances(1000 X, 100 Y) → PiecewiseLinearSurcharge(true, start, [59, 1, 60, 180], [0.10 << 23, 0.05 << 23, 0.08 << 23, 0.03 << 23, 0]) → InvalidateTokenOut → LimitSwap(true)`.

Compare quotes for all `100 Y`:

1. **At the start.** Both resolvers are quoted `1000 × 1.10 = 1100 X`.
2. **After 30 seconds.** The surcharge is about 7.5%. Either resolver can fill for `1075 X`. If A waits for a lower price, B may fill first.
3. **After 60 seconds.** Public fills open at an 8% surcharge. The taker pays `1080 X`.
4. **After 72 seconds.** The surcharge has fallen to 7%. The taker pays `1070 X`.
5. **After 120 seconds.** The surcharge is 3%. The taker pays `1030 X`.
6. **After 300 seconds.** The surcharge reaches zero. The taker pays `1000 X`.

### Composition and order

Place `PiecewiseLinearSurcharge` after balances are available (`StaticBalances`) and before pricing (`LimitSwap` or `LimitSwapFullAmount`).

Set `adjustIn` to the same value in all price adjustment opcodes. For multiple fills, use the fill invalidator for the unadjusted balance (`InvalidateTokenOut` when `adjustIn` is true, `InvalidateTokenIn` when `adjustIn` is false). Take surplus fees in `tokenIn` when `adjustIn` is true and in `tokenOut` when `adjustIn` is false.

### Limitations

The opcode relies on `block.timestamp`, so a linear change in the surcharge takes effect in steps, block by block. On chains with long block times, a rapid drop in the surcharge, e.g. from 5% to 0% in 15 seconds, may produce only two fill windows: one with the initial 5% surcharge and one with no surcharge.

A Dutch auction relies on competition between resolvers to improve the maker's rate. If access is restricted or liquidity is low, a resolver may be able to wait for a lower price without losing the fill to another resolver.
