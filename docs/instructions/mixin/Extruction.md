# Extruction

[Source](../../../contracts/instructions/mixin/Extruction.sol)

`Extruction` calls a contract chosen by the maker. The contract can change the swap balances, amounts and surcharge, consume taker arguments and choose which instruction runs next.

### Encoding

`[address target, bytes extructionArgs]`

`target`: address of the contract that implements `IExtruction.extruction`. It receives the quote or swap flag, the next instruction’s byte offset, the swap query, the current registers and both parties’ arguments.

`extructionArgs`: up to 235 bytes supplied by the maker. The taker supplies their arguments separately at fill time.

### Use case

`Extruction` extends SwapVM with arbitrary validation and pricing logic without redeploying the router. Since the logic runs in a separate contract, it does not count toward the router’s code size limit.

### Example

The maker offers **`100 Y` for `160 X`** plus an auction surcharge. The discount on the surcharge depends on the taker’s membership tier.

The program is `StaticBalances → PiecewiseLinearSurcharge → Extruction → LimitSwapFullAmount`.

Suppose the current surcharge is `40 X`. The target looks up the taker’s tier in the membership contract and discounts only the surcharge:

1. **Silver, 25% off.** The taker saves `10 X` and pays `160 + 30 = 190 X` for all `100 Y`.
2. **Gold, 50% off.** The taker saves `20 X` and pays `160 + 20 = 180 X` for the same `100 Y`.

As the auction surcharge falls, so does the discount. Once the surcharge reaches zero, both takers pay `160 X`.

### Composition and order

The target can resume execution at any byte offset in the program. Place all required checks (`ValidateSeriesEpoch`, `InvalidateBit`, `OnlyTakerTokenBalanceNonZero`, etc.) before `Extruction` so the target cannot skip them.

Place `RequireMinRate` before `Extruction` to enforce the maker’s minimum exchange rate. When execution returns, it checks how much the maker receives per token sold, regardless of how many tokens the maker sells.

To limit how much the maker can sell across all fills, place `StaticBalances → InvalidateTokenOut` before `Extruction`. To limit how much the maker can buy, use `StaticBalances → InvalidateTokenIn` instead. For an AMM, use Aqua or `DynamicBalances` to track the available reserves.

The VM replaces the swap registers with the returned values, removes the reported number of bytes from the front of the taker’s remaining arguments and resumes at the returned byte offset. The target can skip instructions placed after it.

### Limitations

The target can distinguish a quote from a swap. SwapVM cannot guarantee that the target applies the same pricing and validation rules in both cases. Simulate the swap rather than relying on the quote alone.

SwapVM does not pass maker traits, taker traits or protocol fee registers to the target, so the target cannot use them directly to validate or price a swap.

The `Extruction` target can execute arbitrary logic or call third-party contracts. Makers should use only targets they trust. Takers should use `threshold` and trait flags to enforce their fill conditions.
