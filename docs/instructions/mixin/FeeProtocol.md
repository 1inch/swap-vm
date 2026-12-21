# FeeProtocol

[Source](../../../contracts/instructions/mixin/FeeProtocol.sol)

`FeeProtocol` sets third-party fees in either `tokenIn` or `tokenOut`. The taker pays a flat percentage of the net amount. On a single-direction order, the maker can also share extra revenue from a sale or savings on a purchase.

### Encoding

`[uint8 header, (uint8 providerFlags, address provider)[N], (uint8 receiverFlags, address receiver, uint24 feeBps, uint24 surplusBps)[M]]`

`header`: set the high bit to charge fees in `tokenIn` or clear it to charge fees in `tokenOut`. The low four bits hold the total number of entries (`N + M`).

`providerFlags`: bit 7 marks a provider. Bits 6 and 5 enable its flat fee and surplus share, respectively.

`provider`: address of a contract that returns a receiver and both rates from `getRecipientAndFees`. The VM ignores disabled rates.

`receiverFlags`, `receiver`: a zero byte followed by the fixed receiver's address.

`feeBps`: receiver's flat rate on the net amount, where `1e7` means 100%.

`surplusBps`: receiver's share of the maker's price improvement, where `1e7` means 100%.

### Use case

A maker can pay an integrator and a referral partner on each fill. Encode fixed rates if all takers pay the same fees. Use a provider if the integrator offers discounts to some takers.

The opcode supports both AMM and single-direction orders.

### Example

The order's exchange rate is **`1 Y per X`** before fees. The integrator charges 1% and the referral partner charges 2%. Neither takes a share of the maker's price improvement. Compare the two fee tokens:

1. **Fees in X.** The taker pays `103 X`. The maker receives `103 / 1.03 = 100 X` and sends `100 Y` to the taker. The integrator receives `1 X` and the partner receives `2 X`.
2. **Fees in Y.** The taker requests exactly `100 Y`. The maker receives `103 X` and sends `103 Y`: `100 Y` to the taker, `1 Y` to the integrator and `2 Y` to the partner. The fees are 3% of `100 Y`, not of `103 Y`.

### Composition and order

Place `FeeProtocol` before pricing to determine the fee receivers and their rates.

If any receiver has a nonzero `surplusBps` or any provider has the surplus flag set in `providerFlags`, include `FeeProtocolSurplus` with the maker's expected revenue or cost for the entire order.

For an AMM, place `FeeProtocol` before `DynamicBalances` to keep third-party fees out of the reserves. Aqua accounts for these fees through the actual transfers into and out of the position.

For a single-direction order, consider charging fees in `tokenIn` when the maker sells a fixed quantity (`InvalidateTokenOut`) or in `tokenOut` when the maker buys a fixed quantity (`InvalidateTokenIn`).

When the maker buys a fixed quantity, the order can also charge a flat fee in `tokenIn`. This combination does not support surplus fees. Place `FeeProtocol` before `InvalidateTokenIn` so only the input the maker receives counts toward the purchase.

### Limitations

AMM strategies support flat fees only. Set `surplusBps` to zero for every receiver and leave the surplus flag in `providerFlags` unset for every provider.
