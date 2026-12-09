# Jumps

[Source](../../../contracts/instructions/common/Jumps.sol)

## Jump

`Jump` continues execution at `nextPC` unconditionally.

### Encoding

`[uint16 nextPC]`

`nextPC`: absolute byte offset of the instruction to execute next.

### Use case

At the end of one branch, `Jump` skips the alternative branch and resumes at an instruction shared by both paths.

### Example

With balances supplied by Aqua, the program is `Whitelist(listedFee, [resolver]) → FeeFlatIn(30000) → Jump(curve) → <listedFee> → FeeFlatIn(10000) → <curve> → XYCConcentrateSwap(sqrtPriceMin, sqrtPriceMax)`. An unlisted taker pays a 0.3% input fee, then `Jump(curve)` skips the listed fee. The listed resolver jumps directly to the 0.1% input fee. Both paths use the same `XYCConcentrateSwap` curve.

### Composition and order

Place `Jump` after the last instruction of the branch being exited.

### Limitations

The VM does not check whether `nextPC` is a valid destination.

## JumpIfDirection

`JumpIfDirection` jumps to `nextPC` when the address ordering of the swap matches `direction`. Otherwise, execution continues with the next instruction.

### Encoding

`[uint8 direction, uint16 nextPC]`

`direction`: high bit of the first byte. Set it (`0x80`) if the taker pays the lower-address token or clear it (`0x00`) if the taker pays the higher-address token.

`nextPC`: absolute byte offset of the instruction to execute when the direction matches.

### Use case

A strategy can apply different pricing rules in each direction. For example, a low fee in the forward direction lets the pool follow an expected market price change, while a higher fee on reverse swaps makes it more expensive to move the pool price back.

### Example

With balances supplied by Aqua and X at the lower address, the program is `JumpIfDirection(true, curve) → FeeFlatIn(500000) → <curve> → XYCSwap`. An X-to-Y swap jumps straight to the curve and pays no fee. A Y-to-X swap pays a 5% input fee: if the taker sells `100 Y`, the curve prices `95 Y`.

### Composition and order

Place `JumpIfDirection` before the two pricing branches. If the fall-through branch is followed by the other branch, end it with `Jump` to skip the pricing rule for the opposite direction.

### Limitations

The VM does not check whether `nextPC` is a valid destination.

## JumpIfTokenIn

Deprecated. This opcode was designed for strategies with more than two tokens. Each order specifies two tokens, so `JumpIfDirection` can select the branch for either input token.

## JumpIfTokenOut

Deprecated. This opcode was designed for strategies with more than two tokens. Each order specifies two tokens, so `JumpIfDirection` can select the branch for either output token.
