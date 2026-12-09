# DynamicBalances

[Source](../../../contracts/instructions/amm/DynamicBalances.sol)

`DynamicBalances` manages strategy balances. Each swap adds the input amount to one token's reserve and subtracts the output amount from the other. The next swap uses those balances in either direction.

### Encoding

`[uint256 balanceA, uint256 balanceB]`

`balanceA`: initial reserve of the lower-address token, in that token's units.

`balanceB`: initial reserve of the higher-address token, in that token's units.

### Use case

As an alternative to using Aqua as the funding source, the maker signs the strategy directly and grants SwapVM allowances for transfers. The opcode manages the AMM strategy's balances for swaps in either direction.

### Example

The pool starts with **`1000 X` and `6000 Y`**, with no fees. X has the lower address. The program is `DynamicBalances(1000, 6000) → XYCSwap`.

1. **Sell `200 X`.** Neither reserve is stored yet, so the curve uses the initial reserves. The taker receives `200 × 6000 / (1000 + 200) = 1000 Y`. Post-swap reserves: `1000 + 200 = 1200 X` and `6000 − 1000 = 5000 Y`.
2. **Sell `1000 Y`.** The curve now reads `5000 Y` as the input reserve and `1200 X` as the output reserve. The taker receives `1000 × 1200 / (5000 + 1000) = 200 X`. Post-swap reserves: `1000 X` and `6000 Y`.

### Composition and order

Place `DynamicBalances` before the pricing curve (`XYCSwap`, `XYCConcentrateSwap` or `PeggedSwap`). Place it before the maker fee opcode (`FeeFlatIn`) to reinvest the fee. It loads the reserves before those instructions run and records the amounts they return.

Place the protocol fee opcode (`FeeProtocol`) before `DynamicBalances`: protocol fees go to fee receivers and must not be counted as liquidity in the position.

### Limitations

`DynamicBalances` does not support surplus fees (`FeeProtocolSurplus`) because the reserve update does not account for tokens paid out as a surplus fee.

A swap that leaves both balances at zero reverts. A swap that drains only one side is allowed.

Unlike Aqua, `DynamicBalances` does not let the maker dock a strategy. The strategy should include the manual invalidation opcode (`ValidateSeriesEpoch`) so the maker can stop trading when needed.
