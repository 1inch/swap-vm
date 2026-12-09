# DutchAuction

[Source](../../../contracts/instructions/limit/DutchAuction.sol)

`DutchAuction` adds a maker's surcharge and reduces the price multiplier by a fixed percentage each second. The maker's limit price applies once the multiplier falls to `1` or below.

### Encoding

`[uint8 adjustIn, uint40 start, uint64 decay, uint24 surchargeBps]`

`adjustIn`: high bit of the first byte. Set it (`0x80`) to multiply `balanceIn` by the price multiplier for a fixed sale or clear it (`0x00`) to divide `balanceOut` by the same multiplier for a fixed purchase.

`start`: Unix start timestamp in seconds. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order's on-chain announcement.

`decay`: fraction of the previous second's price multiplier retained, scaled by `1e18`. Use a value below `1e18`.

`surchargeBps`: initial surcharge, where `1e7` means 100%. The multiplier starts at `1 + surchargeBps / 1e7`.

### Use case

A maker may not know the current market price for the quantity they want to sell. If the limit price is too high, the order may remain unfilled until the market price rises. If it is too low, the maker may receive less than buyers are ready to pay.

A Dutch auction lets the maker discover the market price on-chain by gradually lowering the asking price. Arbitrageurs compete to fill the order as soon as it becomes profitable.

The maker sets the initial surcharge and how quickly the asking price falls. If no one fills the order during the auction, it stays open at the maker's minimum price.

The opcode uses exponential decay. The asking price drops quickly at first to help discover the market price, then falls more slowly as it approaches the maker's minimum.

![Dutch auction curve](../../assets/dutch-auction-usecase.svg)

### Example

The maker offers **`100 Y` for at least `1000 X`**. The initial surcharge is 20%, so the multiplier starts at `1.2`. The maker sets `decay` to `0.998e18`, reducing the multiplier by 0.2% each second.

Compare quotes for all `100 Y`:

1. **At the start.** The taker pays `1000 × 1.2 = 1200 X`.
2. **After 50 seconds.** The multiplier falls to about `1.086`. The taker pays `floor(1000 × 1.2 × 0.998 ** 50) = 1085 X`.
3. **After 70 seconds.** The multiplier falls to about `1.043`. The taker pays `floor(1000 × 1.2 × 0.998 ** 70) = 1043 X`.
4. **After 100 seconds.** The multiplier is below `1`. The taker pays the maker's minimum of `1000 X`, not `982 X`.

### Composition and order

Place `DutchAuction` after balances are available (`StaticBalances`) and before pricing (`LimitSwap` or `LimitSwapFullAmount`).

Set `adjustIn` to the same value in all price adjustment opcodes. For multiple fills, use the fill invalidator for the unadjusted balance (`InvalidateTokenOut` when `adjustIn` is true, `InvalidateTokenIn` when `adjustIn` is false). Take surplus fees in `tokenIn` when `adjustIn` is true and in `tokenOut` when `adjustIn` is false.

### Limitations

Quotes and swaps revert before `start`. For a relative start with a positive delay, announce the order on-chain first.

The opcode relies on `block.timestamp`, so the surcharge changes in steps, block by block. On chains with long block times, a low decay factor may cause the asking price to fall from above the market price in one block to well below it in the next.

A Dutch auction relies on competition between resolvers to improve the maker's rate. If access is restricted or liquidity is low, a resolver may be able to wait for a lower price without losing the fill to another resolver.

The opcode is experimental. Its behavior may change to support a wider range of configurations.
