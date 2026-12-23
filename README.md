<div align="center">
    <img src="https://raw.githubusercontent.com/1inch/swap-vm/main/.github/1inch_github_w.svg#gh-light-mode-only" alt="1inch">
    <img src="https://raw.githubusercontent.com/1inch/swap-vm/main/.github/1inch_github_b.svg#gh-dark-mode-only" alt="1inch">
</div>

# SwapVM

**Release flow:** `main` for development, one `release/X.Y.Z` branch per release, tags `vX.Y.Z` set by the `TAG` workflow — see [RELEASE_FLOW.md](https://github.com/1inch/ci-workflow-protocol/blob/main/RELEASE_FLOW.md).

[![Github Release](https://img.shields.io/github/v/tag/1inch/swap-vm?sort=semver&label=github)](https://github.com/1inch/swap-vm/releases/latest)
[![CI](https://github.com/1inch/swap-vm/actions/workflows/ci.yml/badge.svg)](https://github.com/1inch/swap-vm/actions/workflows/ci.yml)
[![npm](https://img.shields.io/npm/v/@1inch/swap-vm.svg)](https://www.npmjs.com/package/@1inch/swap-vm)
[![License](https://img.shields.io/badge/License-Degensoft--SwapVM--1.1-orange)](LICENSE)
[![Solidity](https://img.shields.io/badge/Solidity-0.8.30-blue)](https://docs.soliditylang.org/en/v0.8.30/)

**A virtual machine for programmable token swaps.** A maker signs an order (or ships it to Aqua) whose bytecode program prices the swap; a taker executes it. No per-strategy contract deployment.

- [Technical description](docs/DESCRIPTION.md) — order format, execution, settlement, invariants, instruction set, program shapes
- [Whitepaper](docs/whitepaper-swap-vm-1.0.pdf)
- [Deployment guide](DEPLOY.md)

## How it works

An **order** is `{ maker, traits, data }`. `traits` packs flags, the receiver and slice offsets; `data` holds the token pair (`tokenA < tokenB`), optional hook payloads and the **program**.

A **program** is a sequence of instructions:

```
[opcode: 1 byte][argsLength: 1 byte][args: argsLength bytes]
```

Opcode numbers are fixed in [`OpcodeList.sol`](contracts/libs/OpcodeList.sol), banked by family: control `0x00`, debug `0x10`, guards and conditional jumps `0x20`, invalidators `0x40`, curves `0x50`, fees `0x70`, balances `0x90`, rates `0xb0`; `0xf0+` is reserved.

**Swap flow.** The taker calls `swap(order, amount, takerTraitsAndData)`, fixing one side (`isExactIn`) and the direction (`isAToB`). The VM runs the program over a `Context`:

```
Context
├── vm     isStaticContext, nextPC, programPtr, takerArgsPtr, dispatch
├── query  orderHash, maker, taker, tokenIn, tokenOut, isExactIn   (read-only)
├── swap   balanceIn, balanceOut, amountIn, amountOut              (registers)
└── fee    protocol fees to settle in the transfer phase
```

Instructions set balances, apply curves, fees and guards, and leave the missing amount in the registers. After `runLoop()` SwapVM validates maker and taker constraints, runs hooks and callbacks, and moves tokens. `quote()` runs the same program in a static context (`router.asView().quote(...)`), so quote and swap agree.

**Order authorization** is one of:

- **Signature** — EIP-712 over `Order(address maker, uint256 traits, bytes data)`, verified on every fill.
- **Aqua** (`useAquaInsteadOfSignature`) — no signature; `orderHash = keccak256(abi.encode(order))`, balances are read from and settled through [1inch Aqua](https://github.com/1inch/aqua) (`safeBalances`, `pull`, `push`). Custom receiver and WETH unwrapping are not allowed in this mode.

**Balances** come from one of three sources:

| Source  | Instruction       | State                          | Typical use                        |
|---------|-------------------|--------------------------------|------------------------------------|
| Static  | `StaticBalances`  | none, fixed rate               | limit orders, auctions, RFQ        |
| Dynamic | `DynamicBalances` | stored in SwapVM per orderHash | isolated AMM positions             |
| Aqua    | none              | Aqua balances                  | shared liquidity across strategies |

## Instructions

Every instruction is a library with `opcode`, `build(...)`, `parse(...)` and `exec(ctx, args)`.

| Family       | Instructions |
|--------------|--------------|
| Control      | `Stop`, `Revert`, `Salt`, `Jump`, `Extruction` (delegate registers to a maker-chosen contract) |
| Guards       | `Deadline`, `JumpIfDirection`, `JumpIfTokenIn`, `JumpIfTokenOut`, `PrivateOrder`, `Whitelist`, `WhitelistSequential`, `OnlyTakerTokenBalanceNonZero`, `OnlyTakerTokenBalanceGte`, `OnlyTakerTokenSupplyShareGte`, `OnlyTxOriginTokenBalanceNonZero` |
| Invalidation | `InvalidateBit` (one-shot nonce), `InvalidateTokenIn` / `InvalidateTokenOut` (cap cumulative fills), `ValidateSeriesEpoch` (cancel a series by bumping its epoch) |
| Balances     | `StaticBalances`, `DynamicBalances`, `DutchAuction`, `PiecewiseLinearSurcharge`, `Decay` (time-decaying virtual balances) |
| Curves       | `LimitSwap`, `LimitSwapFullAmount`, `XYCSwap` (x·y=k), `XYCConcentrateSwap` (price range), `PeggedSwap` (pegged assets curve) |
| Rates        | `RequireMinRate`, `OraclePriceAdjuster` (one or two Chainlink feeds), `BaseFeeAdjuster` (gas-aware), `FillGridAdjuster` (adjusters select balance in/out with `adjustIn`) |
| Fees         | `FeeFlatIn` / `FeeFlatOut` (LP fee, `BPS = 1e7`), `FeeProtocol` (third-party flat and surplus fees; fixed receivers or an `IProtocolFeeProvider`) |
| Debug        | `Print*`, `PatchSwapRegisters` — only in `*Debug` routers |

> Instruction order is security-critical because instructions read and write the same balance and amount registers. An instruction that calls `ctx.runLoop()` runs the rest of the program before it resumes, so earlier wrappers finish after later ones. Their order determines which adjustments are included when the program prices a swap, checks a limit, or updates reserves. The VM does not enforce that order. Audit every program before production use. See [Wrapping instructions](docs/DESCRIPTION.md#wrapping-instructions).

## Routers

A router is `SwapVM` plus an opcode set, wired together in `_dispatch`.

| Router              | Opcode set     | Scope |
|---------------------|----------------|-------|
| `SwapVMRouter`      | `Opcodes`      | full instruction set |
| `LimitSwapVMRouter` | `LimitOpcodes` | 1D strategies: `StaticBalances`, `LimitSwap*`, invalidators, epochs, whitelists, `PiecewiseLinearSurcharge*`, `BaseFeeAdjuster*`, `FeeProtocol`, `Extruction` |
| `AquaSwapVMRouter`  | `AquaOpcodes`  | AMM curves, `Decay`, `FeeFlatIn`, `FeeProtocol`, guards — for Aqua-shipped strategies |

`*Debug` variants add the debug opcodes. Every router also includes `Simulator` (`simulate`), `Rescuable` (`rescueFunds`, owner-only) and `OrderRegistrator`.

```solidity
contract MyRouter is SwapVM, Opcodes {
    constructor(address aqua, address weth, address owner)
        SwapVM(aqua, weth, owner, "MyRouter", "1") {}

    function _dispatch(Context memory ctx, uint256 opcode, bytes calldata args) internal override {
        _runOpcode(ctx, opcode, args); // or route to your own instruction libraries
    }
}
```

## Makers

### Limit order

```solidity
// Sell 0.5 WETH for 1000 USDC. USDC < WETH by address, so USDC is tokenA.
bytes memory program = bytes.concat(
    StaticBalances.build(1000e6, 0.5e18), // (balanceA, balanceB)
    InvalidateTokenOut.build(),           // partial fills, capped at 0.5 WETH in total
    LimitSwap.build(USDC, WETH)           // taker pays USDC, receives WETH
);

ISwapVM.Order memory order = MakerTraitsLib.build(MakerTraitsLib.Args({
    maker: maker,
    receiver: address(0),                 // 0 = maker
    tokenA: USDC,
    tokenB: WETH,
    shouldUnwrapWeth: false,
    useAquaInsteadOfSignature: false,
    allowZeroAmountIn: false,
    usePermit2: false,                     // true: pull maker tokenOut through Permit2
    hasPreTransferInHook: false,  hasPostTransferInHook: false,
    hasPreTransferOutHook: false, hasPostTransferOutHook: false,
    preTransferInTarget: address(0),  preTransferInData: "",
    postTransferInTarget: address(0), postTransferInData: "",
    preTransferOutTarget: address(0), preTransferOutData: "",
    postTransferOutTarget: address(0), postTransferOutData: "",
    program: program
}));

bytes32 orderHash = router.hash(order); // EIP-712 digest, sign off-chain
```

### Native ETH sell order

[`NativeOrderFactory`](contracts/extensions/native-order/NativeOrderFactory.sol) creates a deterministic
CREATE2 escrow for a signature order funded with ETH. The escrow wraps `msg.value` into WETH, approves
that amount to the router, becomes the order maker and validates fills through ERC-1271.

The factory accepts `traits` and `dataHash`, but does not inspect `data`. Use an explicit receiver, disable Aqua and maker-side Permit2, and make the program sell WETH. `expiration` must be in the future. ERC-1271 rejects fills at `expiration`; include `Deadline.build(expiration)` if quotes must expire at the same time.

Implicit hooks (where the hook target defaults to `order.maker`) are incompatible with native orders because `order.maker` at fill time is the escrow contract. Always encode explicit hook targets — for example, pass `maker: address(0)` to `MakerTraitsLib.build` when the hook target is the user's own address, so `MakerTraitsLib.build` does not elide the target as matching `args.maker`.

Manual external invalidation on the router (`invalidateBit`, `invalidateBits`, `invalidateTokenIn`, `invalidateTokenOut`, `seriesEpoch*`) is not available because those calls are scoped to `msg.sender` and `order.maker` is the escrow contract, instead use general `cancel` method on the escrow contract.

```solidity
bytes32 dataHash = keccak256(makerOrder.data);
address escrow = factory.create{ value: 0.5 ether }(
    makerOrder.traits, dataHash, expiration
);

// address(this) must be the account that called factory.create.
NativeOrder memory nativeOrder = NativeOrderLib.encode(
    address(this), makerOrder.traits, dataHash, expiration
);

ISwapVM.Order memory filledOrder = makerOrder;
filledOrder.maker = escrow;
// 89-byte ERC-1271 signature: traits (32) | dataHash (32) | maker (20) | expiration (5)
bytes memory signature = abi.encodePacked(
    nativeOrder._traits, nativeOrder._dataHash, uint200(nativeOrder._packed >> 56)
);
bytes32 filledOrderHash = router.hash(filledOrder);
```

`NativeOrder` commits the original maker, traits, `dataHash` and `expiration` in the escrow address. The deposit is not part of the commitment. The last 7 bytes of `_packed` are unused: the escrow and factory functions that take a `NativeOrder` ignore them.

- `cancel` lets the maker unwrap and withdraw the current WETH balance at any time.
- `cancelExpired` lets an access-token holder return the balance from `expiration` onward.
- `cancelExpiredForReward` opens from `expiration + cancelDelay` onward. Its reward is
  `min(WETH balance, block.basefee * cancelGasRefund, cancelRewardLimit)`, using the limits configured
  when the factory is deployed.
- `rescueFunds` lets the maker recover ERC-20 tokens or ETH at any time; address zero means ETH.

Cancellation withdraws the current balance but does not revoke the allowance. Before `expiration`, funding
the escrow again can make the order fillable. ERC-1271 validates the commitment, order hash and expiration,
but not the WETH balance or allowance. `quote()` does not run ERC-1271 validation. The program controls
quote deadlines, pricing and fill limits.

### AMM position

```solidity
bytes memory program = bytes.concat(
    DynamicBalances.build(100_000e6, 50e18), // initial reserves, then persisted per orderHash
    FeeFlatIn.build(0.003e7),                // 0.3% LP fee
    XYCSwap.build()                          // x*y=k
);
```

With `useAquaInsteadOfSignature: true`, drop `DynamicBalances`: reserves come from Aqua after `aqua.ship(...)`. The curve bytecode is the same in both modes, and maker `usePermit2` must remain false because Aqua settles maker funds.

### Pegged AMM position

`PeggedSwap.build(anchorA, anchorB, width)` takes raw token quantities in address order. Their ratio includes token decimals and the reference rate. This example encodes `1 DAI = 1.00005 USDC` for DAI with 18 decimals and USDC with 6:

```solidity
// DAI is tokenA and USDC is tokenB.
bytes memory program = bytes.concat(
    DynamicBalances.build(1_000_000e18, 1_000_050e6),
    FeeFlatIn.build(0.0001e7),
    PeggedSwap.build(1_000_000e18, 1_000_050e6, 100e27)
);
```

Swap both balances and anchors when USDC has the lower address. `width` uses `1e27` precision and is capped at `5000e27`.

### Hooks

`IMakerHooks.{pre,post}Transfer{In,Out}` run around each transfer, on the maker or on a target contract encoded in `order.data`. The taker may pass per-hook data.

### Checklist

- Add `Deadline`. Use `InvalidateBit` for one-shot orders, `InvalidateTokenIn` / `InvalidateTokenOut` for partial fills, `ValidateSeriesEpoch` to cancel a whole series at once.
- Guard rates with `RequireMinRate`; consider `Decay` for AMM positions.
- `Salt` makes otherwise identical orders hash differently.
- Authorize the router to pull `tokenOut`: approve the router directly for ERC-20 `transferFrom`, or approve Permit2 and set `usePermit2: true`. Aqua orders use Aqua `pull`.

## Takers

```solidity
bytes memory takerData = TakerTraitsLib.build(TakerTraitsLib.Args({
    taker: address(this),
    isExactIn: true,                       // `amount` is the input amount
    isAToB: true,                          // pay tokenA, receive tokenB
    allowPartialFill: false,               // true: fill up to `amount`, threshold scales pro rata
    usePermit2: false,                     // true: pull taker tokenIn through Permit2
    shouldUnwrapWeth: false,               // unwrap WETH received as tokenOut
    isStrictThresholdAmount: false,        // true: require the exact threshold amount
    isFirstTransferFromTaker: false,       // default: maker's tokenOut is sent first
    useTransferFromAndAquaPush: false,     // Aqua orders: pay via transferFrom instead of pre-pushing
    threshold: abi.encodePacked(minOut),   // 32 bytes (min out / max in) or empty
    to: address(0),                        // 0 = taker
    deadline: uint40(block.timestamp + 5 minutes),
    hasPreTransferInCallback: false, hasPreTransferOutCallback: false,
    preTransferInHookData: "",  postTransferInHookData: "",
    preTransferOutHookData: "", postTransferOutHookData: "",
    preTransferInCallbackData: "", preTransferOutCallbackData: "",
    instructionsArgs: "",                  // read by instructions via ctx.tryChopTakerArgs()
    signature: signature                   // empty for Aqua orders
}));

(uint256 quotedIn, uint256 quotedOut,) = router.asView().quote(order, 1000e6, takerData);
(uint256 amountIn, uint256 amountOut,)  = router.swap(order, 1000e6, takerData);
```

- Reuse the same `takerData` for `quote` and `swap`.
- Send ETH with `swap` when `tokenIn` is WETH; SwapVM wraps it and refunds the excess.
- By default the maker's `tokenOut` is transferred first, so `ITakerCallbacks.preTransferInCallback` can source `tokenIn` flash-swap style. Set `isFirstTransferFromTaker` to pay first.

### Permit2 transfers

Maker and taker opt in independently: maker `usePermit2` controls `tokenOut`, while taker `usePermit2` controls `tokenIn`. The selected mode also applies to protocol-fee transfers on that side.

`usePermit2` routes transfers through an existing Permit2 allowance; it does not submit a Permit2 signature. Before swapping, the token owner must approve the network's Permit2 contract to spend the token and authorize the router as spender in Permit2. For Aqua orders, taker Permit2 applies only when `useTransferFromAndAquaPush` makes the router pull `tokenIn`. Both order tokens must already be deployed contracts; creating orders or strategies for undeployed token addresses is not supported by Permit2.

## Order registry and canonical strategies

- `registerOrder(order, signature)` verifies the order (signature or Aqua balances), records `announcedAt[orderHash]` and emits `OrderRegistered` — on-chain publication for indexers.
- [`Strategies`](contracts/strategies/Strategies.sol) builds canonical bytecode from typed arguments (`buildLimitOrder`, `buildXYCConcentrateOrder`, `buildFusionOrder`) behind an allow-listed prefix of validation-only instructions, so integrators can verify a program's shape on-chain.

## Core invariants

Every program should hold these; [`CoreInvariants`](test/solidity/invariants/CoreInvariants.t.sol) checks them:

1. **Symmetry** — `exactIn(X) → Y` implies `exactOut(Y) → X` within rounding.
2. **Additivity** — splitting a swap must not beat a single swap (sub-additive; strictly additive is the ideal).
3. **Quote/swap consistency** — `quote` returns what `swap` executes.
4. **Monotonicity** — larger trades get an equal or worse price.
5. **Rounding favors the maker** — `amountIn` rounds up, `amountOut` rounds down.
6. **Balance sufficiency** — revert when `amountOut > balanceOut`.
7. **Liveness** — a depleted side can be refilled by swapping the other way.

```solidity
contract MyProgramTest is Test, OpcodesDebug, CoreInvariants {
    function test_Invariants() public {
        ISwapVM.Order memory order = _createOrder(buildMyProgram());

        InvariantConfig memory config = _getDefaultConfig();
        config.exactInTakerData = _signAndPackTakerData(order, true, 0);
        config.exactOutTakerData = _signAndPackTakerData(order, false, type(uint256).max);
        // config.skipAdditivity / skipMonotonicity for stateless or fixed-rate programs

        assertAllInvariantsWithConfig(swapVM, order, address(tokenA), address(tokenB), config);
    }
}
```

Full example: [`ExampleInvariantUsage.t.sol`](test/solidity/invariants/ExampleInvariantUsage.t.sol).

## Security

- Per-order transient reentrancy lock (EIP-1153) around `swap`.
- EIP-712 signed orders; Aqua orders are authorized by Aqua balances.
- Programs can only combine the router's instruction set; settlement happens in SwapVM after the program, never inside an instruction. `Extruction` calls a maker-chosen contract — treat it as strategy risk.
- The owner role is limited to `rescueFunds` for tokens stuck in the router.
- Audits: [SECURITY.md](SECURITY.md#audits) links the reports for v1 and v1.0.2, including [OpenZeppelin — 1inch Aqua and SwapVM MVP v1.0](https://www.openzeppelin.com/news/1inch-aqua-and-swapvm-mvp-v1.0-audit).
- Vulnerabilities and the bug bounty: [SECURITY.md](SECURITY.md). Never report a vulnerability in a public issue.

## Deployment

Release **v1.0.x** router: `0x111111338c5091E8440b67B168bAe16a668AC0De` on Ethereum, Base, Optimism, Polygon, Arbitrum, Avalanche, BNB Chain, Linea, Sonic, Unichain, Gnosis, zkSync, Cronos, Monad and HyperEVM. It exposes the v1.0 ABI, `swap(order, tokenIn, tokenOut, amount, takerData)`.

`main` uses `swap(order, amount, takerTraitsAndData)` and is deployed with Hardhat Ignition — see [DEPLOY.md](DEPLOY.md).

## Development

```bash
yarn install
yarn build           # hardhat compile (viaIR, slow on first run)
yarn test            # Solidity and TypeScript tests
yarn size            # production-profile contract sizes
yarn snapshot:check  # gas snapshots
```

```bash
npm install @1inch/swap-vm
```

## License

`LicenseRef-Degensoft-SwapVM-1.1` — see [LICENSE](LICENSE), [LICENSES/](LICENSES) and [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES). Licensing inquiries: license@degensoft.com, legal@degensoft.com.
