# Decay

[Source](../../../contracts/instructions/amm/Decay.sol)

`Decay` delays the price change for backward swaps. It records the input and output amounts in each direction and applies them as virtual-balance resistance to swaps in the opposite direction. For an isolated swap, this adjustment initially restores the pre-swap reserves for backward pricing. The resistance then decreases linearly over the configured period.

### Encoding

`[uint16 period]`

`period`: the decay duration in seconds.

### Use case

A user swap can create an arbitrage opportunity for a backward swap. `Decay` spreads that opportunity across several blocks, reducing the value that can be extracted from the curve.

`Decay` makes a classic same-block sandwich unprofitable. The attacker must wait until at least the next block for a profitable backrun and then compete with other arbitrageurs for it.

![Arbitrage profit after the same user swap, with and without Decay](../../assets/decay-usecase.svg)

### Example

The pool starts with **`10000 X` and `10000 Y`** and no outstanding resistance. Assume the market price stays at **`1 Y per X`**, there are no fees, and the decay period spans five equally spaced block intervals.

1. **User swap, block 0.** The user pays `10000 X`. On the curve `X × Y = 100M`, doubling X halves Y, so the user receives `5000 Y`. The actual reserves are now `(20000, 5000)`, implying a spot price of `5000 / 20000 = 0.25 Y per X`.
2. **Backward quote, same block.** `Decay` records the user's `10000 X` input and `5000 Y` output. For `Y → X`, the effective reserves are `(20000 − 10000, 5000 + 5000) = (10000, 10000)`. The backward spot price is still `1 Y per X`: there is no profit from reversing the swap in this block.
3. **First block after the swap.** After one block, 80% of the original resistance remains: `(8000, 4000)`. The effective reserves are `(12000, 9000)`, so X now costs `0.75 Y per X` at the margin. An arbitrageur buys X until the backward spot price returns to `1 Y per X`, paying about `1392 Y` for `1608 X` and earning about **`215 X`**. The effective reserves after the trade are approximately `(18392 − 8000, 6392 + 4000) = (10392, 10392)`.

| Block | Actual reserves | Virtual resistance | Effective reserves | Paid | Received | Profit |
|---|---:|---:|---:|---:|---:|---:|
| 1 | `(20000, 5000)` | `(8000, 4000)` | `(12000, 9000)` | `1392 Y` | `1608 X` | `215 X` |
| 2 | `(18392, 6392)` | `(6000, 3000)` | `(12392, 9392)` | `1396 Y` | `1604 X` | `208 X` |
| 3 | `(16789, 7789)` | `(4000, 2000)` | `(12789, 9789)` | `1400 Y` | `1600 X` | `200 X` |
| 4 | `(15188, 9188)` | `(2000, 1000)` | `(13188, 10188)` | `1403 Y` | `1597 X` | `193 X` |
| 5 | `(13592, 10592)` | `(0, 0)` | `(13592, 10592)` | `1407 Y` | `1593 X` | `187 X` |

By block 5, the resistance from the user's swap is zero. The last trade leaves actual reserves of about `(11998, 11998)`. Across the five trades, the arbitrageur earns about **`1003 X`**.

**Plain XYC, same user swap.** In block 0, the arbitrageur pays `5000 Y` and receives `10000 X` in one backward swap, returning the actual reserves from `(20000, 5000)` to `(10000, 10000)`. At `1 Y per X`, the profit is **`5000 X`** in one trade versus about **`1003 X`** across five trades with `Decay`.

### Composition and order

`Decay` should execute after balances are available (either from Aqua as the funding source or from the `DynamicBalances` opcode) and before the pricing curve (`XYCSwap`, `XYCConcentrateSwap`, or `PeggedSwap`).

The maker fee opcode (`FeeFlatIn`) should come after `Decay` to decay reinvested fees as well as the swap amount.

### Limitations

The swap volume to decay is limited to `uint112`. Swaps resulting in decaying amounts that exceed the limitation would revert.

`Decay` does not prevent an earlier swap in the same direction from moving the price against the user. The user still needs to set a threshold amount that reflects the slippage they are willing to accept.

`Decay` relies on arbitrageurs competing for backward swaps. If no one trades during the decay period, whether because the position goes unmonitored or because trades are censored, the resistance can expire and leave the full arbitrage opportunity available.

Each swap adds to the remaining resistance for its direction and restarts the decay period for the combined amount. This can prolong existing resistance. For example, suppose 1M units of resistance decay over 60 seconds. After 30 seconds, 500K remain. If a swap in the same direction adds 10K, the combined 510K starts a new 60-second decay period. At the original 60-second mark, 255K remain, compared with 5K if the two amounts had decayed separately. This limitation has little practical impact when the decay period is short.
