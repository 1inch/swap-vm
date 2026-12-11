# FeeFlatIn

[Source](../../../contracts/instructions/mixin/FeeFlatIn.sol)

`FeeFlatIn` lets the maker keep a percentage of the taker's gross input in `tokenIn`. The curve prices only the input left after the fee.

### Encoding

`[uint24 feeBps]`

`feeBps`: maker fee as a fraction of the gross input, with `1e7` representing 100%. The builder accepts `0 <= feeBps < 1e7`; `100000` encodes 1%.

### Use case

An AMM maker wants fees to grow the position. The taker's full payment goes to the maker, but only the net input buys output on the curve. The next trade can use the retained fee as liquidity.

### Example

A signed order starts with **`99 X` and `200 Y`** in `DynamicBalances`. It uses `XYCSwap`, a 1% input fee and no protocol fee. These are alternative fills from the same reserves:

- **Sell `100 X`.** The maker fee is `1 X`. The curve prices `99 X` net and returns `99 × 200 / (99 + 99) = 100 Y`.
- **Buy exactly `100 Y`.** The curve needs `100 × 99 / (200 − 100) = 99 X`. Adding the fee brings the gross payment to `99 / 0.99 = 100 X`.

In either fill, the maker's receiver gets the full `100 X` and the taker gets `100 Y`. The recorded reserves become `199 X` and `100 Y`, including the `1 X` fee. There is no separate fee transfer.

### Composition and order

Use `DynamicBalances → FeeFlatIn → XYCSwap` to reinvest the fee. On exact input, `FeeFlatIn` removes the fee before pricing and restores it afterward. If the curve uses less input in a partial fill, the fee is recalculated from the net input actually used. On exact output, the curve prices first and `FeeFlatIn` adds the fee on return. Aqua-funded orders receive the input, including the maker fee, in the position.

Put `FeeProtocol` before `DynamicBalances` so protocol fees are not counted as liquidity. With `FeeFlatIn`, charge the protocol fee in `tokenIn`. Both rates then apply to the input credited to the position, including the maker fee but excluding the protocol fee. `FeeFlatIn` is not designed for an output-side protocol fee.

### Limitations

The fee rounds up in base units of `tokenIn`. For a positive rate, an exact input of one base unit leaves none for pricing; a fill returning zero output reverts.
