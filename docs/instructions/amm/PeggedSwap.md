# PeggedSwap

[Source](../../../contracts/instructions/amm/PeggedSwap.sol)

`PeggedSwap` is a swap curve with finite reserves for assets that trade near a known exchange rate.

The curve prices a swap by keeping the sum of the two reserve contributions constant. Each balance is measured relative to its own anchor.

```text
contribution(balance, anchor) = sqrt(balance / anchor) + width * (balance / anchor)
invariant = contribution(balanceIn, anchorIn) + contribution(balanceOut, anchorOut)
```

### Encoding

`[uint144 anchorA, uint144 anchorB, uint104 width]`

`anchorA`, `anchorB`: nonzero reference reserves in each token’s units, lower-address token first. For a `1 Y per X` peg between a 6-decimal token and an 18-decimal token, anchors of `1000e6` and `1000e18` both represent 1K whole tokens.

`width`: the linear weight that controls how quickly the price moves away from the peg as one reserve runs low. It is encoded in `e27` representation and limited to the range `0.25e27 <= width <= 5000e27`.

### Use case

For a stablecoin pair, a larger width lets the taker trade more at prices close to the peg. The trade-off is that less input is needed to buy the entire output reserve.

![Pegged curve](../../assets/pegged-swap-usecase.svg)

### Example

The pool starts at its anchors: **`1000 USDC` and `1000 DAI`**, width 5, no fees.

1. **Sell `500 USDC`.** The taker receives about `488 DAI`. Post-swap reserves: `1500 USDC` and `512 DAI`.
2. **Buy exactly `312 DAI`.** The taker pays about `339 USDC`. Post-swap reserves: `1839 USDC` and `200 DAI`.

### Composition and order

`PeggedSwap` should execute after balances are available (either from Aqua as the funding source or from the `DynamicBalances` opcode) and after the fee opcodes (`FeeProtocol` for protocol fees and `FeeFlatIn` for maker fees) have patched the user amounts.

### Limitations

For stETH/wstETH or similar assets whose peg shifts as rewards accumulate, arbitrageurs would extract part of the rewards.

The curve has predictable reserves at the boundary but no guaranteed price boundaries.

As reserves grow due to fee reinvestment or artificial balance increases, the curve flattens because the linear term grows faster, so the effective width may change slightly from its initial value. Fee reinvestment is considered a minor factor. If the reserves need to be increased, reship the strategy with new balances instead of pushing funds directly into Aqua strategy.
