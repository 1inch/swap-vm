# XYCConcentrate

[Source](../../../contracts/instructions/amm/XYCConcentrate.sol)

`XYCConcentrateSwap` concentrates liquidity within a price range. It adds a virtual offset to each real reserve and applies the constant-product curve to the resulting balances.

The curve derives liquidity from the reserves and the encoded bounds. The effective reserves satisfy:

```text
effectiveA = balanceA + liquidity * 1e18 / sqrtPriceMax
effectiveB = balanceB + liquidity * sqrtPriceMin / 1e18
effectiveA * effectiveB = liquidity ** 2
```

### Encoding

`[uint256 sqrtPriceMin, uint256 sqrtPriceMax]`

`sqrtPriceMin`, `sqrtPriceMax`: square roots of the lower and upper price bounds, respectively, scaled by `1e18`. Prices are in token B per token A in their base units, where A has the lower address. Valid bounds satisfy `0 < sqrtPriceMin < sqrtPriceMax`.

### Use case

Concentrate liquidity over specified piece of XYC curve.

![Concentrated XYC curve](../../assets/xyc-concentrate-usecase.svg)

### Example

The pool starts with **`1500 X` and `1000 Y`**, with no fees. X has the lower address. For a range of `0.5 Y per X` to `1.25 Y per X`, the encoded bounds are approximately `0.71e18` and `1.12e18`, assuming both tokens have 18 decimals. Liquidity is about `6000`, giving offsets of about `5366 X` and `4242 Y`. The effective reserves start at about `6866 X` and `5242 Y`.

1. **Sell `300 X`.** The taker receives `300 × 5242 / (6866 + 300) ≈ 219 Y`. With the same real reserves, [XYCSwap](./XYCSwap.md) would pay `300 × 1000 / (1500 + 300) ≈ 167 Y`. Post-swap reserves: `1800 X` and `781 Y` (effective: `7166 X` and `5023 Y`).
2. **Buy `1000 X`.** The taker pays `1000 × 5023 / (7166 − 1000) ≈ 815 Y`. Post-swap reserves: `800 X` and `1595 Y` (effective: `6166 X` and `5837 Y`).

### Composition and order

`XYCConcentrateSwap` should execute after balances are available (either from Aqua as the funding source or from the `DynamicBalances` opcode) and after the fee opcodes (`FeeProtocol` for protocol fees and `FeeFlatIn` for maker fees) have patched the user amounts.

### Limitations

The position provides liquidity only within the specified price range. At either price bound, one reserve is exhausted, so the position can trade only back into the range.

Rounding in the liquidity calculation can favor the taker by a few wei. At extremely low liquidity, the curve can quote nonzero output for zero input. Consider including a maker fee in the program. Leave `allowZeroAmountIn` unset to reject zero-input swaps.
