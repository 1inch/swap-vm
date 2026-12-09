# Whitelist

[Source](../../../contracts/instructions/common/Whitelist.sol)

`Whitelist` is a conditional opcode that jumps to `nextPC` if the taker's address matches a listed entry. Otherwise, execution continues on the default branch.

### Encoding

`[uint16 nextPC, uint80 allowedTakers[N]]`

`nextPC`: absolute byte offset of the instruction to execute for a listed taker.

`allowedTakers`: list of taker addresses, each encoded as the low 80 bits (last 10 bytes) of the address.

### Use case

A maker can charge listed takers a lower fee or let them skip an access check that other takers have to pass.

### Example

The program is `Whitelist(pointer, [resolverA, resolverB]) → OnlyTakerTokenBalanceNonZero(accessToken) → <pointer> → StaticBalances(100, 200) → LimitSwap(false)`. Either listed resolver jumps directly to `StaticBalances` at `<pointer>`. An unlisted taker reaches the same pricing only if they hold the access token.

### Composition and order

Place `Whitelist` where the program branches on the taker's address.

To restrict the order to listed takers only, place `Revert` on the default branch.

### Limitations

The VM does not check whether `nextPC` is a valid destination.

The check compares only the last 10 bytes of the caller's address. Matching a specific taker's suffix takes an expected `2^80` trials. Even so, avoid "free money" orders for accounts whose addresses have long been public. A birthday collision is a different case: finding two addresses with the same suffix is feasible, but controlling both does not grant access to an order reserved for a third party.
