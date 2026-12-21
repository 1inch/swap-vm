# WhitelistSequential

[Source](../../../contracts/instructions/common/WhitelistSequential.sol)

`WhitelistSequential` gives listed takers access in stages. Before `start`, all quotes and swaps revert. Each listed taker jumps to `nextPC` once their interval starts and keeps that access. Unlisted takers continue on the default branch once the final interval ends.

### Encoding

`[uint40 start, uint16 nextPC, (uint16 duration, uint80 allowedTaker)[N]]`

`start`: Unix timestamp in seconds when the first taker becomes eligible. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order's on-chain announcement.

`nextPC`: absolute byte offset of the instruction to execute for an eligible listed taker.

`duration`: seconds between this taker's unlock time and the next taker's. For the last entry, it is the delay until the public path opens. A zero duration adds no delay.

`allowedTaker`: low 80 bits (last 10 bytes) of the taker's address.

### Use case

A maker can give one resolver a head start, invite a second if the order remains open, then accept public fills. Listed and unlisted takers can still trade on different terms after the public window opens.

A relative start time lets the maker schedule the whitelist windows from the order's announcement. For example, the first window can open when a multisig reaches its signature threshold and announces the order.

### Example

The maker offers **`100 Y` for `100 X`** before fees, starting at `12:00:00 UTC`. X has the lower address. The protocol fee is charged in X: 1% for listed resolvers A and B, and 2% for unlisted takers.

The program is `WhitelistSequential(start, listedFee, [A, B], [60, 120]) → FeeProtocol(true, [(receiver, 200000, 0)], []) → Jump(pricing) → <listedFee> → FeeProtocol(true, [(receiver, 100000, 0)], []) → <pricing> → StaticBalances(100 X, 100 Y) → InvalidateTokenOut → LimitSwap(true)`.

Compare quotes to buy the full `100 Y` while the order is unfilled:

1. **Before `12:00:00`.** All quotes revert, including A's.
2. **At `12:00:00`.** A is quoted `101 X`: `100 X` for the maker and `1 X` for the fee receiver. Quotes from B and unlisted takers still revert.
3. **At `12:01:00`.** B joins A. Both are quoted `101 X`; unlisted takers still cannot fill.
4. **At `12:03:00`.** Unlisted takers are quoted `102 X`, including a `2 X` protocol fee. A and B keep the `101 X` quote.

### Composition and order

Place `WhitelistSequential` where the program branches on the taker's address and scheduled start time.

To restrict the order to listed takers only, place `Revert` on the default branch.

### Limitations

The VM does not check whether `nextPC` is a valid destination.

The check compares only the last 10 bytes of the caller's address. Matching a specific taker's suffix takes an expected `2^80` trials. Even so, avoid "free money" orders for accounts whose addresses have long been public. A birthday collision is a different case: finding two addresses with the same suffix is feasible, but controlling both does not grant access to an order reserved for a third party.
