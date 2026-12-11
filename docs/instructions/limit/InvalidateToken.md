# InvalidateToken

[Source](../../../contracts/instructions/limit/InvalidateToken.sol)

The names follow the taker: `tokenIn` goes to the maker and `tokenOut` comes from the maker. Each opcode keeps its own fill counter per maker, order hash, and token on the router.

## InvalidateTokenIn

`InvalidateTokenIn` caps the cumulative input the maker can buy. It subtracts earlier fills from `balanceIn` before pricing and records the actual input after a successful swap.

### Encoding

`[]`

### Use case

A maker buying `100 X` wants to stop after receiving `100 X`, even if the price paid in Y changes between fills.

### Example

The maker wants to buy **`100 X` for `200 Y`**, with no fees. A taker paying `40 X` receives `80 Y`. The invalidator records `40 X` bought, leaving `60 X` of input capacity and `120 Y` to spend on the next fill.

### Composition and order

Keep the whole-order input fixed. Apply fees, surcharges, and oracle adjustments on the output side (`adjustIn = false` for price adjustments). Place any whole-order surplus estimate before `InvalidateTokenIn`. The invalidator scales the output balance and surcharge down to the unfilled fraction, rounding both down. Put [FillGridAdjuster](./FillGridAdjuster.md) after it and the curve last.

Place a [base-fee refund](./BaseFeeAdjuster.md) before the invalidator to prorate it, or after it to discount the remaining order. Use the invalidator once on the pricing path.

### Limitations

A quote does not reserve capacity. The maker can cancel the remainder with `invalidateTokenIn(orderHash, tokenIn)` while the order is not executing. Cancellation sets the counter to `type(uint256).max`. A zero starting input capacity or a capacity below the recorded fill makes pricing revert.

## InvalidateTokenOut

`InvalidateTokenOut` caps the cumulative output the maker can sell. It subtracts earlier fills from `balanceOut` before pricing and records the actual output after a successful swap.

### Encoding

`[]`

### Use case

A maker selling `100 Y` wants to stop after delivering `100 Y`, even if the proceeds in X change between fills.

### Example

The maker offers **`100 Y` for `160 X`** before adjustments. The program is `StaticBalances → FeeProtocol → PiecewiseLinearSurcharge → InvalidateTokenOut → LimitSwap`. A constant 25% premium raises the whole-order input balance to `200 X`, including `40 X` of surcharge. The protocol fee adds 10% of the maker's X proceeds for one receiver, with no surplus fee. Two takers fill the order consecutively.

1. **Buy exactly `25 Y`.** The maker receives a quarter of `200 X`, or `50 X`. The taker pays `55 X`: `50 X` to the maker and `5 X` to the fee receiver. The invalidator records `25 Y` sold, leaving `75 Y`.
2. **Request `90 Y` with partial fills allowed.** The invalidator passes `75 Y` and `200 × 75 / 100 = 150 X` to the curve. The remaining surcharge is `40 × 75 / 100 = 30 X`, already included in the `150 X`. The taker receives the last `75 Y` and pays `165 X`: `150 X` to the maker and `15 X` to the receiver. The recorded total is `100 Y`; nothing more can be sold.

### Composition and order

Keep the whole-order output fixed. Apply fees, surcharges, and oracle adjustments on the input side (`adjustIn = true` for price adjustments). Place any whole-order surplus estimate before `InvalidateTokenOut`. The invalidator scales the input balance and surcharge to the unfilled fraction, rounding the maker’s proceeds up and the surcharge down. Put [FillGridAdjuster](./FillGridAdjuster.md) after it and the curve last.

Place a [base-fee refund](./BaseFeeAdjuster.md) before the invalidator to prorate it, or after it to discount the remaining order. Use the invalidator once on the pricing path.

### Limitations

A quote does not reserve capacity. The maker can cancel the remainder with `invalidateTokenOut(orderHash, tokenOut)` while the order is not executing. Cancellation sets the counter to `type(uint256).max`. A zero starting output capacity or a capacity below the recorded fill makes pricing revert.
