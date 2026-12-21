# Controls

[Source](../../../contracts/instructions/common/Controls.sol)

## Salt

`Salt` changes the order hash without changing the swap behavior.

### Encoding

`[bytes salt]` or `[uint64 salt]`

`salt`: arbitrary salt.

### Use case

The order hash includes the maker, maker traits, and the order data, including the program. Identical orders have the same hash. Give each order a different salt when its fills should be tracked separately.

### Example

The maker signs two orders to sell **`100 Y` for `200 X`**, both with the same deadline. Y has the lower address. The program is `Salt(salt) → Deadline(expiry) → StaticBalances(100, 200) → InvalidateTokenOut → LimitSwap(false)`.

With the same salt, both orders have the same hash and share one fill counter: takers can buy `100 Y` in total. With different salts, each order has its own counter: takers can buy `100 Y` from each, or `200 Y` in total.

### Composition and order

Place `Salt` anywhere in the program, including on a branch the swap never reaches. Its bytes affect the hash whether or not it executes.

### Limitations

No notable limitations.

## Revert

`Revert` rejects a quote or swap with `InstructionRevert(exception)`.

### Encoding

`[bytes exception]` or `[bytes4 exception]`

`exception`: error data included in `InstructionRevert`, either as four fixed bytes or as a byte string.

### Use case

A conditional instruction can select a branch that the order does not allow. For example, `Whitelist` sends listed and unlisted takers down different branches. The maker can set different fees or prices for each branch, or use `Revert` to reject unlisted takers.

### Example

The program is `Whitelist(pointer, [resolver]) → Revert(0x00000001) → <pointer> → StaticBalances(100, 200) → LimitSwap(false)`. The listed resolver jumps to `StaticBalances` at `<pointer>` and continues to pricing. An unlisted taker reaches `Revert` and gets `InstructionRevert(0x00000001)` instead of a quote.

### Composition and order

Place `Revert` on the rejected execution path. Any path that reaches it reverts, even if an earlier instruction has already priced the fill.

### Limitations

No notable limitations.

## Stop

`Stop` ends bytecode execution, like a `Jump` to the end of the program.

### Encoding

`[]`

### Use case

Independent branches are encoded sequentially in calldata. Execution stops automatically at the end of the program, not at the end of each branch. To avoid falling through to the next branch, use `Stop` to finish execution or `Jump` to continue at another instruction.

### Example

With balances supplied by Aqua, the program is `Whitelist(pointer, [resolver]) → PeggedSwap(anchorA, anchorB, 5e27) → Stop → <pointer> → PeggedSwap(anchorA, anchorB, 50e27)`. An unlisted taker trades at width 5, then `Stop` skips the second curve. The listed resolver jumps directly to the curve with width 50.

### Composition and order

Place `Stop` after the last instruction the branch should execute. If both branches still need to run shared instructions, use `Jump` to reach those instructions instead.

### Limitations

No notable limitations.

## Deadline

`Deadline` rejects a quote or swap when the block timestamp is later than the maker's deadline.

### Encoding

`[uint40 deadline]`

`deadline`: Unix timestamp in seconds. The top bit is the relative time flag. If set, the remaining 39 bits encode a duration in seconds from the order's on-chain announcement.

### Use case

A maker can offer a price until a specific time or for a fixed period after announcing the order.

A relative deadline sets the length of the execution window without fixing its start time. For example, a five-minute window can start when a multisig reaches its signature threshold and announces the order.

### Example

For an absolute deadline of `12:00:00 UTC`, a fill at `12:00:00` passes the check; one at `12:00:01` would revert.

### Composition and order

Place `Deadline` before pricing to reject expired orders early. The taker's own deadline applies independently.

### Limitations

Pair a relative deadline with an absolute deadline so the signatures cannot be used to fill the order if the multisig reaches its signature threshold too late.
