# RequireMinRate

[Source](../../../contracts/instructions/common/RequireMinRate.sol)

`RequireMinRate` rejects a fill if the program returns too little input for the output the maker sells. It tests the rate for the whole fill, not the curve's spot price, and does not change either amount.

### Encoding

`[uint64 rateA, uint64 rateB]`

`rateA`, `rateB`: quantities of the lower- and higher-address tokens, respectively, in each token's units. Together they encode the price ratio.

### Use case

`RequireMinRate` enforces the strategy's minimum exchange rate, for example when `Extruction` supplies the price.

### Example

X has the lower address and 6 decimals; Y has 18 decimals. The program is `RequireMinRate(1e6, 2e18) → Extruction(target, args)`. The guard checks the returned amounts against the same ratio in both directions: **`1 X` for `2 Y`**.

1. **X → Y: the maker sells `10 Y`.** The maker receives at least `5 X`. A quote of `5 X` in for `10 Y` out passes; `4 X` in reverts.
2. **Y → X: the maker buys `10 Y`.** The maker pays at most `5 X`. A quote of `10 Y` in for `5 X` out passes; `6 X` out reverts.

### Composition and order

Place `RequireMinRate` before the pricing and amount adjustments it should check, including `Extruction` if it supplies the price. After the remaining program returns, the guard requires `amountIn / amountOut >= rateIn / rateOut`.

A fee wrapper placed outside the `RequireMinRate` guard can still change the amounts afterward. Place `FeeProtocol` before `RequireMinRate` so the guard excludes the fees retained for third parties. The taker's own threshold applies independently.

### Limitations

The guard checks a minimum rate in either direction. To specify a price range for an AMM, use `JumpIfDirection` to select a separate rate for each direction. For a price quoted in X per Y, one guard sets the minimum the maker receives when selling Y; the other sets the maximum the maker pays when buying Y. `RequireMinRate` checks only the input and output amounts of the current swap. If pricing is faulty or a malicious `Extruction` target quotes inconsistent prices, the gap between the limits can allow both fills to pass while the taker gets back more than they put in.

The guard is not suitable for setting a curve's price boundaries. For example, a large trade on `XYCSwap` can meet the minimum rate for the fill while pushing the spot price well below the intended lower bound. This can lock out smaller reverse swaps: only a sufficiently large reverse swap can move the price back.

The guard does not account for surplus fees. The maker pays them during settlement, after the rate check, so the maker's effective rate may fall below the minimum. Set the estimate in `FeeProtocolSurplus` so that the implied rate is at least the minimum rate. Otherwise, even a fill at the minimum rate counts as a price improvement.
