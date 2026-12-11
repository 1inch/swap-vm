# FeeProtocol

[Source](../../../contracts/instructions/mixin/FeeProtocol.sol)

`FeeProtocol` configures third-party fees in either `tokenIn` or `tokenOut`. The taker pays each flat fee as a percentage of the net amount. On a one-directional order, receivers can also share the maker's price improvement over a [FeeProtocolSurplus](./FeeProtocolSurplus.md) estimate.

### Encoding

`[uint8 header, (uint8 providerFlags, address provider)…, (uint8 receiverFlags, address receiver, uint24 feeBps, uint24 surplusBps)…]`

`header`: bit 7 selects `tokenIn` when set and `tokenOut` when clear. The low four bits hold the total item count; the other bits are zero. The builder writes providers first, then fixed receivers, with no separate list lengths. The 255-byte payload fits at most 12 providers alone or 9 fixed receivers alone: `1 + 21 × providers + 27 × receivers <= 255`.

`providerFlags`, `provider`: bit 7 marks a provider; bits 6 and 5 enable its flat and surplus rates, respectively. The other bits are zero. The [provider](../../../contracts/instructions/interfaces/IProtocolFeeProvider.sol) returns the receiver and both rates for the order hash, maker, taker, token pair and exact-in/out mode. A disabled rate is ignored.

`receiverFlags`, `receiver`: a zero byte followed by the fixed recipient's address.

`feeBps`, `surplusBps`: the receiver's flat rate on the net amount and share of the maker's improvement, respectively. Both use `1e7` for 100%; `100000` encodes 1%. A zero recipient or two zero rates skips the entry. Across active entries, the flat rates and the surplus rates must each sum to less than `1e7`, or the quote and swap revert.

### Use case

A maker wants an integrator and a referral partner paid on each fill. Encode their shares directly when the same rates apply to everyone. Use a provider when, for example, the integrator gives different takers different discounts.

### Example

An order trades **`1 X` for `1 Y`** before fees. The integrator charges 1% and the referral partner 2%, with no maker or surplus fee. Compare two alternative fee configurations:

- **Input fee, sell `103 X`.** The taker's gross payment includes `3 X` in fees. The curve prices `103 / 1.03 = 100 X` net, so the maker gets `100 X` and sends the taker `100 Y`. The integrator gets `1 X` and the partner `2 X`.
- **Output fee, buy exactly `100 Y`.** To deliver `100 Y` net, the curve prices `103 Y` gross. The taker pays `103 X` to the maker. The maker spends `103 Y`: `100 Y` to the taker, `1 Y` to the integrator and `2 Y` to the partner. The flat fees are 3% of `100 Y`, not of `103 Y`.

### Composition and order

`FeeProtocol` resolves its receivers before pricing. When the taker fixes the fee-bearing side, it removes the input fee or adds the output fee before the curve runs. On return it restores the gross input or deducts the fee from gross output, using the actual amounts if the fill was reduced. The router pays the receivers at settlement, not while pricing.

Put `FeeProtocol` before `DynamicBalances` so protocol fees are not counted as liquidity. If the maker also charges [FeeFlatIn](./FeeFlatIn.md), use `FeeProtocol → DynamicBalances → FeeFlatIn → curve` with protocol fees in `tokenIn`. With [FeeFlatOut](./FeeFlatOut.md), put `FeeFlatOut` before `FeeProtocol`.

For a one-directional limit order, charge in `tokenIn` when the maker caps the sale of `tokenOut`, or in `tokenOut` when the maker caps the purchase of `tokenIn`. For a surplus share, use the same fee token in `FeeProtocolSurplus` and place it after `FeeProtocol` but before the token invalidator. Without it, settlement uses a zero estimate, not the maker's limit price.

### Limitations

Use only one `FeeProtocol` on each executed path: nested instances overwrite the same receiver list on return. Flat fees and each receiver's share round down in the fee token's base units; any remainder from the split stays with the maker.

A provider can change its answer between quote and swap, and a provider revert prevents either from completing.
