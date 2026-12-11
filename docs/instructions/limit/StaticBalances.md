# StaticBalances

[Source](../../../contracts/instructions/limit/StaticBalances.sol)

`StaticBalances` loads the same two pricing balances each time an order runs. The maker encodes them in token-address order; the instruction assigns them to `balanceIn` and `balanceOut` according to the taker's swap direction.

### Encoding

`[uint256 balanceA, uint256 balanceB]`

`balanceA`: whole-order balance of the token with the lower address, in that token's base units.

`balanceB`: whole-order balance of the token with the higher address, in that token's base units.

### Use case

For a signed limit order, the maker can specify the amount offered and the payment wanted without depositing reserves. The two balances express the terms of the whole order. A [token invalidator](./InvalidateToken.md) accounts for what has already traded.

### Example

The maker offers **`300 X` for `2 Y`**, with no fees. X has the lower address and 6 decimals; Y has 18. The program is `StaticBalances(300e6, 2e18) → InvalidateTokenOut → LimitSwap(false)`.

1. **Pay `0.5 Y`.** Y is the input, so `StaticBalances` loads `2 Y` into `balanceIn` and `300 X` into `balanceOut`. The taker receives `0.5 × 300 / 2 = 75 X`. The invalidator records `75 X` sold.
2. **Quote the remainder.** `StaticBalances` again loads `2 Y` and `300 X`. The invalidator, not the balance loader, reduces them to `1.5 Y` and `225 X`. A taker can buy the remaining `225 X` for `1.5 Y`.

### Composition and order

Place `StaticBalances` before any adjustment or invalidator that reads the balances and before the pricing curve. Running it again overwrites both balances but does not reset the amounts or surcharge. Aqua-funded orders already load balances from Aqua.

### Limitations

The encoded amounts are not funds or allowances. A signed order can quote successfully yet fail to settle if the maker lacks the output tokens or has not authorized the transfer. Without a fill invalidator, a swap does not reduce the quantities available to the next quote.

The builder accepts zero balances. A token invalidator that divides by a zero starting capacity reverts.
