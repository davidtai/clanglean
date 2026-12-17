# Whole-Unit Statement Semantics & Shared-Opaque Primitive Contract

This document defines the canonical whole-unit Lean 4 statement semantics,
explicit operand typing, node-accounting verdict contract, and shared-opaque
primitive rule implemented in `stmt_ir.zig` and shared by `clanglean`,
`metalean`, `ziglean`, and `llvmlean`.

## 1. Core Invariant (Node Accounting)

Every extractor walks the **entire** target unit (function or kernel body).

- Every AST/IR node outside the explicit no-op list (`ParenExpr`, `NullStmt`,
  `CompoundStmt` container, comments, debug metadata) must either lower into a
  typed `Expr` / `Stmt` node or emit `unverified(node_kind, file, line)`.
- A unit with one or more `unverified` sites produces **no** proved Lean term;
  its machine verdict is `unverified` with the list of `(node_kind, file, line)`
  sites.
- Erasing options (`field: ""`, `leaves: null`, silent site filters, span-only
  declarations, skeleton strings, default opaque leaves) are forbidden.
- Ambiguous function or instruction selection is a hard error.

## 2. Explicit Operand Types (`Ty`)

Every expression carries its exact scalar, pointer, or tile type:

- Floating-point: `f16`, `bf16`, `f32`, `f64`
- Signed integer: `i8`, `i16`, `i32`, `i64`
- Unsigned integer: `u8`, `u16`, `u32`, `u64`
- Boolean: `bool`
- Buffer / pointer: `ptr(elem_ty)`
- Cooperative tile: `tile(m, n, elem_ty)`

Rules:
- Arithmetic, division, remainder, and shift operators carry their exact `Ty`
  (float vs signed vs unsigned; `bf16` multiply is distinct from `f32` multiply).
- Both explicit and implicit casts emit `Expr.cast(from_ty, to_ty, is_implicit, arg)`.
  Implicit narrowing or FP conversions are never stripped.
- FMA (`Expr.fma(ty, a, b, c)`) is strictly distinct from `add(mul(a, b), c)`.
- Memory loads (`Expr.load(ty, buf, idx)`) preserve both buffer identity and
  the full index expression.

## 3. Statement Semantics (`Stmt`)

A unit executes as a pure state transformer `UnitState → UnitState`:

```lean
structure UnitState where
  locals : String → Val
  mem    : String → Val → Val
  ret    : Option Val
  barriers : List String
```

Every statement lowers to an exact state update:

| Construct | `Stmt` IR | Lean Semantics |
|---|---|---|
| Local declaration | `let_local(name, ty, init)` | `st.setLocal name (eval st init)` |
| Local assignment / compound op | `assign_local(name, ty, rhs)` | `st.setLocal name (eval st rhs)` (compound `x -= y` desugars to `sub ty (local x) y`) |
| Memory write | `store_mem(buf, idx, ty, val)` | `st.storeMem buf (eval st idx) (eval st val)` (functional update `mem[buf, idx ↦ val]`) |
| Guard / conditional | `ite(cond, then_body, else_body)` | `if evalBool st cond then exec st then_body else exec st else_body` |
| Bounded loop | `bounded_for(ivar, start, stop, step, body)` | `List.foldl (fun s i => exec (s.setLocal ivar i) body) st (boundedRange (eval st start) (eval st stop) (eval st step))` |
| Barrier | `barrier(scope)` | `st.applyBarrier scope` (shared-opaque state transition) |
| Return | `ret(val)` | `{ st with ret := some (eval st val) }` |
| Sequence | `seq(stmts)` | `stmts.foldl execStmt st` |
| Unmodeled construct | `unverified(kind, file, line)` | Marks entire unit `unverified` (no Lean definition emitted) |

Only structured, bounded loops (`start`, `stop`, positive `step`, no unstructured
`goto` or irreducible CFG) lower to `bounded_for`. Any unstructured control flow
emits `unverified`.

## 4. Shared-Opaque Primitive Rule (`OpaquePrim`)

Hardware collective, shuffle, barrier, and matrix-tile intrinsics are modeled
as **opaque primitives** with **zero numeric or algebraic axioms**:

- Allowlisted primitives:
  - `simd_sum(val)`
  - `simd_max(val)`
  - `simd_min(val)`
  - `simd_shuffle_down(val, delta)`
  - `simd_shuffle_xor(val, mask)`
  - `simd_broadcast(val, lane)`
  - `threadgroup_barrier(scope)`
  - `mpp_matmul2d(m, n, k, trans_a, trans_b, a, b, acc)`
  - `mpp_matmul2d_int8(m, n, k, a, b, acc)`
- **Equivalence rule:** Two units are equal at a primitive **only** when both
  apply the **exact same primitive** to **equal argument terms** (including
  every lane, delta, mask, scope, and dimension argument).
- **No numeric claims:** No associativity, commutativity, distributivity, or
  identity axioms are introduced for any primitive or floating-point operator.
- **Fail-closed calls:** Any call not on the allowlist (and not an inlined pure
  helper verified under the same node-accounting rules) emits
  `unverified(call:<callee>, file, line)`.

## 5. Normalized Unit Hash (`unit_hash`)

`unitHashSha256` computes the SHA-256 hex digest of the canonical S-expression
serialization of the whole-unit `UnitIR` (name, typed parameters, and every
typed `Stmt` / `Expr` node). It is invariant to whitespace and comments, and
changes on any edit to types, casts, indices, loop bounds, guards, barriers,
primitives, or operation order.
