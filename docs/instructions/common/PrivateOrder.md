# PrivateOrder

[Source](../../../contracts/instructions/common/PrivateOrder.sol)

`PrivateOrder` reserves an order for a designated taker.

### Encoding

`[uint80 allowedTaker]`

`allowedTaker`: low 80 bits (last 10 bytes) of the designated taker's address.

### Use case

A maker and a taker can settle a trade on terms they have already agreed on.

### Example

If Alice is the agreed taker, the maker includes `PrivateOrder(alice)` before pricing. When Alice calls the router, execution continues. A caller with a different address suffix gets `PrivateOrderInvalidTaker`.

### Composition and order

Place `PrivateOrder` before pricing and before any split into branches that it should protect.

### Limitations

The check compares only the last 10 bytes of the caller's address. Matching a specific taker's suffix takes an expected `2^80` trials. Even so, avoid "free money" orders for accounts whose addresses have long been public. A birthday collision is a different case: finding two addresses with the same suffix is feasible, but controlling both does not grant access to an order reserved for a third party.
