# FeeProtocolSurplus

[Source](../../../contracts/instructions/mixin/FeeProtocolSurplus.sol)

`FeeProtocolSurplus` scales the maker's expected revenue or cost to the part of the order actually filled. At settlement, the maker shares only the extra input received on a sell order or the output saved on a buy order.

### Encoding

`[uint8 isTokenIn, uint128 estimated]`

`isTokenIn`: high bit of the first byte. Set it (`0x80`) when the maker sells a fixed quantity (fees in `tokenIn`) or clear it (`0x00`) when the maker buys a fixed quantity (fees in `tokenOut`).

`estimated`: amount the maker expects to receive in `tokenIn` or spend in `tokenOut` for the entire order, in the fee token's units.

### Use case

A Dutch auction lets the maker discover the market price on-chain. If the order fills at a higher price than the maker expected, the maker can share the extra revenue with a third party, such as the platform itself.

### Example

The maker shares 25% of any price improvement with a partner. Compare two orders:

1. **The maker sells `100 Y` and expects `200 X`.** A taker buys `40 Y` for `100 X`. The maker expected `200 × 40 / 100 = 80 X`. The partner receives 25% of the extra `20 X`, or `5 X`. The maker keeps `95 X`.
2. **The maker buys `100 X` and expects to spend `220 Y`.** A taker sells `50 X` for `102 Y`. The maker expected to spend `220 × 50 / 100 = 110 Y`. The partner receives 25% of the `8 Y` saving, or `2 Y`. The maker spends `104 Y` in total.

### Composition and order

Place `FeeProtocolSurplus` after balances are available (`StaticBalances`). If the order tracks the filled quantity, place it before the fill invalidator (`InvalidateTokenOut` when `isTokenIn` is true, `InvalidateTokenIn` when `isTokenIn` is false).

Include `FeeProtocol` in the program and set `isTokenIn` to the same value in both instructions.

### Limitations

Use surplus fees only on single-direction orders. An AMM trades in both directions and has no single estimate of revenue or cost for the entire position.

Surplus fees are unsupported when the maker's fixed order quantity is zero (`balanceOut` for a sell order or `balanceIn` for a buy order). The expected rate to compare against is undefined due to division by zero.
