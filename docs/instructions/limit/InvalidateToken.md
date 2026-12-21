# InvalidateToken

[Source](../../../contracts/instructions/limit/InvalidateToken.sol)

## InvalidateTokenIn

`InvalidateTokenIn` limits how much `tokenIn` the maker can buy across all fills of an order. It subtracts previous purchases from `balanceIn` and scales `balanceOut` and the surcharge to the unfilled fraction.

### Encoding

`[]`

### Use case

A maker can buy a fixed quantity of X from several takers even if the price in Y changes between fills.

### Example

The maker wants to buy **`100 X` for at most `240 Y`** in a Dutch auction.

1. **A taker sells `40 X`.** The maker offers `150 Y` for `100 X`. The taker receives `150 × 40 / 100 = 60 Y`.
2. **Another taker offers `70 X`.** The auction now offers `200 Y` for `100 X`. Only `60 X` remain to buy, so the maker pays `200 × 60 / 100 = 120 Y` for those `60 X`.

In total, the maker bought **`100 X` for `180 Y`**.

### Composition and order

Place `InvalidateTokenIn` after balances are available (`StaticBalances`) and before pricing (`LimitSwap`) so the maker buys at most the remaining quantity.

### Limitations

The purchase limit is `balanceIn` when `InvalidateTokenIn` runs. To keep it fixed, charge fees in `tokenOut` and set `adjustIn` to false for price adjustments.

## InvalidateTokenOut

`InvalidateTokenOut` limits how much `tokenOut` the maker can sell across all fills of an order. It subtracts previous sales from `balanceOut` and scales `balanceIn` and the surcharge to the unfilled fraction.

### Encoding

`[]`

### Use case

A maker can sell a fixed quantity of Y to several takers even if the proceeds in X change between fills.

### Example

The maker offers **`240 Y` for at least `100 X`** in a Dutch auction.

1. **A taker buys `60 Y`.** The asking price for `240 Y` is `160 X`. The taker pays `160 × 60 / 240 = 40 X`.
2. **Another taker requests `200 Y`.** The asking price for `240 Y` has fallen to `120 X`. Only `180 Y` remain to sell, so the taker pays `120 × 180 / 240 = 90 X` for those `180 Y`.

In total, the maker sold **`240 Y` for `130 X`**.

### Composition and order

Place `InvalidateTokenOut` after balances are available (`StaticBalances`) and before pricing (`LimitSwap`) so the maker sells at most the remaining quantity.

### Limitations

The sale limit is `balanceOut` when `InvalidateTokenOut` runs. To keep it fixed, charge fees in `tokenIn` and set `adjustIn` to true for price adjustments.
