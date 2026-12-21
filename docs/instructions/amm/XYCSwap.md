# XYCSwap

[Source](../../../contracts/instructions/amm/XYCSwap.sol)

`XYCSwap` prices a swap by keeping the product of the two reserves constant: `X × Y = C`.

```text
amountOut = amountIn * balanceOut / (balanceIn + amountIn)
amountIn = amountOut * balanceIn / (balanceOut - amountOut)
```

### Encoding

`[]`

### Use case

`XYCSwap` is the simplest AMM curve. It supports the full price range.

![XYCSwap curve](../../assets/xyc-usecase.svg)

### Example

The pool starts with **`600 X` and `600 Y`**, with no fees. The reserve product is `600 × 600 = 360000`.

1. **Sell `300 X`.** The input reserve rises to `900 X`, so the pool must keep `360000 / 900 = 400 Y`. The taker receives `200 Y`. Post-swap reserves: `900 X` and `400 Y`.
2. **Buy `100 Y`.** This leaves `300 Y` in the pool, so the input reserve must reach `360000 / 300 = 1200 X`. The taker pays `1200 − 900 = 300 X`, the same input as in the first swap for half as much output. Post-swap reserves: `1200 X` and `300 Y`.

### Composition and order

Place `XYCSwap` after balances are available (Aqua or `DynamicBalances`) and after any fee opcodes (`FeeProtocol` for protocol fees, `FeeFlatIn` for maker fees).

### Limitations

If a strategy starts with one reserve at zero or reaches that state later, the entire remaining reserve can be bought for one unit of `tokenIn`. `XYCSwap` cannot reach that state on its own, but a complex strategy using opcodes such as `JumpIfDirection` or `Extruction` may drain one of the reserves, creating this risk.
