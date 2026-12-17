// SPDX-License-Identifier: Apache-2.0
const std = @import("std");
const ir = @import("stmt_ir.zig");
const testing = std.testing;

test "whole-unit Lean emission covers locals, memory update, bounded loop, ite guard, casts, and opaque primitives" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f32_ty: ir.Ty = .{ .scalar = .f32 };
    const bf16_ty: ir.Ty = .{ .scalar = .bf16 };
    const u32_ty: ir.Ty = .{ .scalar = .u32 };
    const bool_ty: ir.Ty = .{ .scalar = .bool_ty };

    const zero = try a.create(ir.Expr);
    zero.* = .{ .const_float = .{ .literal = "0.0", .ty = .f32 } };
    const start_e = try a.create(ir.Expr);
    start_e.* = .{ .param = .{ .name = "tid", .ty = u32_ty } };
    const stop_e = try a.create(ir.Expr);
    stop_e.* = .{ .param = .{ .name = "width", .ty = u32_ty } };
    const step_e = try a.create(ir.Expr);
    step_e.* = .{ .param = .{ .name = "lsize", .ty = u32_ty } };
    const ivar_e = try a.create(ir.Expr);
    ivar_e.* = .{ .local = .{ .name = "i", .ty = u32_ty } };

    // v = float(x[i]); acc = acc + v * v
    const load_x = try a.create(ir.Expr);
    load_x.* = .{ .load = .{ .buf = "x", .idx = ivar_e, .ty = bf16_ty } };
    const cast_x = try a.create(ir.Expr);
    cast_x.* = .{ .cast = .{ .from_ty = bf16_ty, .to_ty = f32_ty, .is_implicit = false, .arg = load_x } };
    const v_loc = try a.create(ir.Expr);
    v_loc.* = .{ .local = .{ .name = "v", .ty = f32_ty } };
    const sq = try a.create(ir.Expr);
    sq.* = .{ .bin_op = .{ .op = .mul, .ty = f32_ty, .lhs = v_loc, .rhs = v_loc } };
    const acc_loc = try a.create(ir.Expr);
    acc_loc.* = .{ .local = .{ .name = "acc", .ty = f32_ty } };
    const acc_next = try a.create(ir.Expr);
    acc_next.* = .{ .bin_op = .{ .op = .add, .ty = f32_ty, .lhs = acc_loc, .rhs = sq } };

    const loop_body = [_]ir.Stmt{
        .{ .let_local = .{ .name = "v", .ty = f32_ty, .init = cast_x } },
        .{ .assign_local = .{ .name = "acc", .ty = f32_ty, .value = acc_next } },
    };

    // Shared-opaque simd_sum + simd_broadcast(val, 0)
    const sum_args = [_]*const ir.Expr{acc_loc};
    const simd_sum = try ir.makePrimExpr(a, "simd_sum", f32_ty, &sum_args);
    const lane0 = try a.create(ir.Expr);
    lane0.* = .{ .const_int = .{ .value = 0, .ty = .u32 } };
    const bcast_args = [_]*const ir.Expr{ simd_sum, lane0 };
    const bcast = try ir.makePrimExpr(a, "simd_broadcast", f32_ty, &bcast_args);

    // Guard: if (weighted) out[i] = bfloat16_t(w[i] * inv) else out[i] = bfloat16_t(inv)
    const cond = try a.create(ir.Expr);
    cond.* = .{ .param = .{ .name = "weighted", .ty = bool_ty } };
    const inv_loc = try a.create(ir.Expr);
    inv_loc.* = .{ .local = .{ .name = "inv", .ty = f32_ty } };
    const load_w = try a.create(ir.Expr);
    load_w.* = .{ .load = .{ .buf = "w", .idx = ivar_e, .ty = f32_ty } };
    const w_mul = try a.create(ir.Expr);
    w_mul.* = .{ .bin_op = .{ .op = .mul, .ty = f32_ty, .lhs = load_w, .rhs = inv_loc } };
    const to_bf16_w = try a.create(ir.Expr);
    to_bf16_w.* = .{ .cast = .{ .from_ty = f32_ty, .to_ty = bf16_ty, .is_implicit = false, .arg = w_mul } };
    const to_bf16_u = try a.create(ir.Expr);
    to_bf16_u.* = .{ .cast = .{ .from_ty = f32_ty, .to_ty = bf16_ty, .is_implicit = false, .arg = inv_loc } };

    const then_body = [_]ir.Stmt{
        .{ .store_mem = .{ .buf = "out", .idx = ivar_e, .ty = bf16_ty, .value = to_bf16_w } },
    };
    const else_body = [_]ir.Stmt{
        .{ .store_mem = .{ .buf = "out", .idx = ivar_e, .ty = bf16_ty, .value = to_bf16_u } },
    };

    const unit: ir.UnitIR = .{
        .name = "norm_unit",
        .params = &.{
            .{ .name = "x", .ty = .{ .ptr = .bf16 } },
            .{ .name = "w", .ty = .{ .ptr = .f32 } },
            .{ .name = "out", .ty = .{ .ptr = .bf16 } },
            .{ .name = "width", .ty = u32_ty },
            .{ .name = "weighted", .ty = bool_ty },
        },
        .body = &.{
            .{ .let_local = .{ .name = "acc", .ty = f32_ty, .init = zero } },
            .{ .bounded_for = .{ .ivar = "i", .start = start_e, .stop = stop_e, .step = step_e, .body = &loop_body } },
            .{ .let_local = .{ .name = "inv", .ty = f32_ty, .init = bcast } },
            .{ .barrier = "mem_threadgroup" },
            .{ .ite = .{ .cond = cond, .then_body = &then_body, .else_body = &else_body } },
            .{ .ret = inv_loc },
        },
    };

    try testing.expect(try unit.isVerified(a));
    var out = std.Io.Writer.Allocating.init(a);
    try unit.emitLean(a, &out.writer);
    const lean = out.written();
    try testing.expect(std.mem.indexOf(u8, lean, "Stmt.boundedFor \"i\"") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "Expr.prim .simdSum (Ty.scalar .f32)") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "Expr.prim .simdBroadcast (Ty.scalar .f32)") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "Stmt.barrier \"mem_threadgroup\"") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "Stmt.ite ") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "Stmt.storeMem \"out\"") != null);

    // Deterministic unit hash sensitive to operand/cast/primitive changes.
    const h1 = try unit.unitHashSha256(a);
    const h2 = try unit.unitHashSha256(a);
    try testing.expectEqualStrings(&h1, &h2);

    // Changing broadcast lane 0 -> 1 must change the unit hash!
    lane0.* = .{ .const_int = .{ .value = 1, .ty = .u32 } };
    const h3 = try unit.unitHashSha256(a);
    try testing.expect(!std.mem.eql(u8, &h1, &h3));
}

test "unverified node fails closed and opaque primitive allowlist enforces exact name and arity" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f32_ty: ir.Ty = .{ .scalar = .f32 };
    const x = try a.create(ir.Expr);
    x.* = .{ .param = .{ .name = "x", .ty = f32_ty } };

    // Unknown primitive or wrong arity rejected.
    const one_arg = [_]*const ir.Expr{x};
    try testing.expectError(error.UnknownPrimitive, ir.makePrimExpr(a, "fast_approx_magic", f32_ty, &one_arg));
    try testing.expectError(error.InvalidPrimitiveArity, ir.makePrimExpr(a, "simd_broadcast", f32_ty, &one_arg));

    // Unverified site inside nested branch marks the entire unit unverified.
    const c_true = try a.create(ir.Expr);
    c_true.* = .{ .const_bool = true };
    const bad_then = [_]ir.Stmt{
        .{ .unverified = .{ .node_kind = "CXXThrowExpr", .file = "host.cpp", .line = 42 } },
    };
    const bad_unit: ir.UnitIR = .{
        .name = "bad_unit",
        .params = &.{.{ .name = "x", .ty = f32_ty }},
        .body = &.{
            .{ .ite = .{ .cond = c_true, .then_body = &bad_then, .else_body = &.{} } },
        },
    };
    try testing.expect(!(try bad_unit.isVerified(a)));
    var lean_buf = std.Io.Writer.Allocating.init(a);
    try testing.expectError(error.UnverifiedUnit, bad_unit.emitLean(a, &lean_buf.writer));

    var diag_buf = std.Io.Writer.Allocating.init(a);
    const n = try bad_unit.emitUnverifiedDiagnostics(a, &diag_buf.writer);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqualStrings("unverified(CXXThrowExpr, host.cpp:42)\n", diag_buf.written());
}

test "fma, select, unOp, tile types, and implicit cast preservation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f32_ty: ir.Ty = .{ .scalar = .f32 };
    const f16_ty: ir.Ty = .{ .scalar = .f16 };
    const tile_ty: ir.Ty = .{ .tile = .{ .m = 16, .n = 16, .elem = .bf16 } };
    const neg_one = try a.create(ir.Expr);
    neg_one.* = .{ .const_int = .{ .value = -1, .ty = .i32 } };
    const p_a = try a.create(ir.Expr);
    p_a.* = .{ .param = .{ .name = "a", .ty = f32_ty } };
    const p_b = try a.create(ir.Expr);
    p_b.* = .{ .param = .{ .name = "b", .ty = f32_ty } };
    const p_c = try a.create(ir.Expr);
    p_c.* = .{ .param = .{ .name = "c", .ty = f32_ty } };

    const fma_e = try a.create(ir.Expr);
    fma_e.* = .{ .fma = .{ .ty = f32_ty, .a = p_a, .b = p_b, .c = p_c } };
    const rsqrt_e = try a.create(ir.Expr);
    rsqrt_e.* = .{ .un_op = .{ .op = .rsqrt_precise, .ty = f32_ty, .arg = fma_e } };
    const imp_narrow = try a.create(ir.Expr);
    imp_narrow.* = .{ .cast = .{ .from_ty = f32_ty, .to_ty = f16_ty, .is_implicit = true, .arg = rsqrt_e } };
    const cond = try a.create(ir.Expr);
    cond.* = .{ .bin_op = .{ .op = .lt, .ty = .{ .scalar = .i32 }, .lhs = neg_one, .rhs = neg_one } };
    const sel = try a.create(ir.Expr);
    sel.* = .{ .select = .{ .ty = f16_ty, .cond = cond, .then_val = imp_narrow, .else_val = imp_narrow } };

    const unit: ir.UnitIR = .{
        .name = "typed_ops",
        .params = &.{.{ .name = "t", .ty = tile_ty }},
        .body = &.{.{ .ret = sel }},
    };
    var out = std.Io.Writer.Allocating.init(a);
    try unit.emitLean(a, &out.writer);
    const lean = out.written();
    try testing.expect(std.mem.indexOf(u8, lean, "(Ty.tile 16 16 .bf16)") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "(Expr.fma (Ty.scalar .f32)") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "(Expr.unOp .rsqrtPrecise") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "(Expr.cast (Ty.scalar .f32) (Ty.scalar .f16) true ") != null);
    try testing.expect(std.mem.indexOf(u8, lean, "(Expr.select (Ty.scalar .f16)") != null);
}
