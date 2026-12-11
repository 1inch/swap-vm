# Extruction

[Source](../../../contracts/instructions/mixin/Extruction.sol)

`Extruction` lets the maker call an external contract as an instruction. The contract can return new balances, amounts and surcharge, consume taker arguments, and choose which instruction runs next.

### Encoding

`[address target, bytes extructionArgs]`

`target`: address of the maker's [IExtruction](../../../contracts/instructions/interfaces/IExtruction.sol) implementation.

`extructionArgs`: up to 235 bytes for the target, extending to the end of the instruction without a length prefix. The taker's instruction arguments arrive separately at fill time.

### Use case

A maker already maintains a price list in another contract. The order can use that contract for pricing while keeping the maker's minimum rate and maximum sale quantity in the program.

### Example

The maker offers **`100 Y`** on a signed order with a minimum rate of `2 X per Y` and no fees. The target accepts X for Y; the maker encodes the list ID in `extructionArgs` and the taker supplies the one-byte list version they expect.

1. **Sell `40 X`.** The version matches and the list price is `2 X per Y`. The target returns `40 X` in and `20 Y` out, leaving the other registers unchanged. It reports one byte consumed and returns the supplied `nextPC`, the byte offset immediately after `Extruction`.
2. **Finish the fill.** Here `Extruction` is the last instruction. On return, `InvalidateTokenOut` counts `20 Y` against the maker's cap and `RequireMinRate` checks the resulting rate. The taker pays the maker `40 X` and receives `20 Y`; `80 Y` remain available.

### Composition and order

The example uses `StaticBalances → RequireMinRate → InvalidateTokenOut → Extruction`. The two checks come before the target in program order so they see its result when execution returns. For an AMM, use Aqua or `DynamicBalances` to account for the maker's available reserves. The taker can set a minimum output or maximum input independently.

The target receives the quote/swap flag, `nextPC`, the read-only swap query, the current registers and both sets of arguments. The VM removes the reported number of bytes from the front of the remaining taker arguments and resumes at the returned byte offset.

### Limitations

A quote uses `staticcall`; a swap uses `call` and the target can change its own state. If the program calls the same target twice, the second call can therefore see different state in a swap than in a quote. A target revert, an invalid return encoding, or a request to consume more taker bytes than remain makes the fill revert.
