# TokenValidators

[Source](../../../contracts/instructions/common/TokenValidators.sol)

## OnlyTakerTokenBalanceNonZero

`OnlyTakerTokenBalanceNonZero` rejects the fill if the router caller’s balance of the specified token is zero.

### Encoding

`[address token]`

`token`: address of the contract whose `balanceOf(taker)` is checked. It can be an ERC-20 token or an ERC-721 collection.

### Use case

Reserve a price for callers that hold a membership token.

### Example

A wallet holding one membership NFT passes the check when it calls the router directly. If the wallet calls through a settlement contract that holds no membership NFT, the check reverts because the contract is the taker.

### Composition and order

Place the check before pricing on each path reserved for members.

### Limitations

The balance is checked only at execution time. A temporarily held token counts.

With EIP-7702, a holder can delegate their account to code that lets others fill orders through it without transferring the membership NFT.

## OnlyTxOriginTokenBalanceNonZero

`OnlyTxOriginTokenBalanceNonZero` rejects the fill if the transaction origin’s balance of the specified token is zero.

### Encoding

`[address token]`

`token`: address of the contract whose `balanceOf(tx.origin)` is checked.

### Use case

Let a member fill through a settlement contract without transferring the membership token to that contract.

### Example

Alice holds a membership NFT and submits a fill through a settlement contract. The settlement contract is the taker, but the check passes because it reads Alice’s NFT balance.

### Composition and order

Place the check before pricing on each path reserved for members.

### Limitations

The balance is checked only at execution time. A temporarily held token counts.

When a token holder sends a transaction, any contract invoked during that transaction can pass the check, even if the holder never intended to fill the order.

An NFT held by a multisig contract cannot qualify the multisig for a fill: the contract cannot be `tx.origin`.

## OnlyTakerTokenBalanceGte

`OnlyTakerTokenBalanceGte` rejects the fill if the taker’s balance is below a fixed minimum.

### Encoding

`[address token, uint256 amount]`

`token`: address of the contract whose `balanceOf(taker)` is checked.

`amount`: minimum balance the taker needs.

### Use case

Offer a price to takers who hold at least a specified quantity of a token, regardless of its total supply.

### Example

Token M has 6 decimals. `OnlyTakerTokenBalanceGte(M, 20e6)` accepts a taker holding `20 M` and rejects one holding `19 M`.

### Composition and order

Place the check before pricing on each path reserved for qualifying takers.

### Limitations

The opcode checks the taker’s current balance, not how long the taker has held the tokens. A flash loan can satisfy the minimum for a single transaction.

## OnlyTakerTokenSupplyShareGte

`OnlyTakerTokenSupplyShareGte` rejects the fill if the taker holds less than the specified fraction of the token’s total supply.

### Encoding

`[address token, uint64 share]`

`token`: address of the contract providing `balanceOf(taker)` and `totalSupply()`.

`share`: minimum fraction of the total supply the taker needs to hold, from `0` to `1e18` (100%).

### Use case

Offer a price to takers who hold at least a specified share of a token’s supply.

### Example

`OnlyTakerTokenSupplyShareGte(M, 0.02e18)` requires a 2% share. A taker holding `20 M` out of `1000 M` passes. If the supply rises to `2000 M` and the taker still holds `20 M`, their share falls to 1% and the check reverts.

### Composition and order

Place the check before pricing on each path reserved for qualifying takers.

### Limitations

The opcode checks the taker’s current share, not how long the taker has held the tokens. A flash loan can satisfy the minimum for a single transaction.
