# FeeFlatOut

[Source](../../../contracts/instructions/mixin/FeeFlatOut.sol)

`FeeFlatOut` lets the maker keep a percentage of the gross output in `tokenOut`. The taker receives the output left after the fee.

### Encoding

`[uint24 feeBps]`

`feeBps`: maker fee as a fraction of the gross output, with `1e7` representing 100%. The builder accepts `0 <= feeBps < 1e7`; `100000` encodes 1%.

### Use case

A maker wants to earn the token the position sells without adding that fee back to its pricing reserves. The curve accounts for the gross output, but only the net amount leaves the maker's wallet.

### Example

A signed order starts with **`100 X` and `200 Y`** in `DynamicBalances`. It uses `XYCSwap`, a 1% output fee and no protocol fee. These are alternative fills from the same reserves:

- **Sell `100 X`.** The curve returns `100 × 200 / (100 + 100) = 100 Y` gross. The maker keeps `1 Y` and sends the taker `99 Y` net.
- **Buy exactly `99 Y`.** The order prices `99 / 0.99 = 100 Y` gross. The curve needs `100 × 100 / (200 − 100) = 100 X`; after the fee the taker receives the requested `99 Y`.

In either fill, the maker receives `100 X` and spends `99 Y`. With `FeeFlatOut` before `DynamicBalances`, the recorded reserves become `200 X` and `100 Y`. The maker keeps the extra `1 Y` outside those reserves. There is no separate fee transfer.

### Composition and order

Use `FeeFlatOut → DynamicBalances → XYCSwap` to keep the fee outside the tracked position. On exact output, `FeeFlatOut` increases the request before pricing to cover the fee. In both modes it subtracts the fee from the gross output the curve actually returns, including when a partial fill reduces that output.

Put `FeeProtocol` before `DynamicBalances` so protocol fees are not counted as liquidity. Put `FeeFlatOut` before `FeeProtocol`: if both fees use `tokenOut`, the maker fee is calculated on the output left after the protocol fee.

### Limitations

Putting `DynamicBalances` before `FeeFlatOut` reinvests the retained output instead. That changes the next price: splitting a trade can then give the taker more total output than one trade of the same size.

The fee rounds up in base units of `tokenOut`. For a positive rate, a gross output of one base unit leaves zero for the taker and the fill reverts.
