// SPDX-License-Identifier: Apache-2.0
//! Shared whole-unit statement IR, explicit operand typing, shared-opaque
//! primitive allowlist, node-accounting verdict tracker, canonical Lean 4
//! emitter, and normalized unit-hash generator for clanglean/metalean/ziglean/llvmlean.

const std = @import("std");
const Allocator = std.mem.Allocator;
const S = []const u8;

pub const Error = error{
    UnverifiedUnit,
    UnknownPrimitive,
    InvalidPrimitiveArity,
    InvalidStep,
    OutOfMemory,
};

pub const ScalarTy = enum {
    f16,
    bf16,
    f32,
    f64,
    i8,
    u8,
    i16,
    u16,
    i32,
    u32,
    i64,
    u64,
    bool_ty,

    pub fn leanName(self: ScalarTy) S {
        return switch (self) {
            .f16 => ".f16",
            .bf16 => ".bf16",
            .f32 => ".f32",
            .f64 => ".f64",
            .i8 => ".i8",
            .u8 => ".u8",
            .i16 => ".i16",
            .u16 => ".u16",
            .i32 => ".i32",
            .u32 => ".u32",
            .i64 => ".i64",
            .u64 => ".u64",
            .bool_ty => ".bool",
        };
    }
};

pub const Ty = union(enum) {
    scalar: ScalarTy,
    ptr: ScalarTy,
    tile: struct { m: u32, n: u32, elem: ScalarTy },

    pub fn writeLean(self: Ty, w: *std.Io.Writer) !void {
        switch (self) {
            .scalar => |s| try w.print("(Ty.scalar {s})", .{s.leanName()}),
            .ptr => |s| try w.print("(Ty.ptr {s})", .{s.leanName()}),
            .tile => |t| try w.print("(Ty.tile {d} {d} {s})", .{ t.m, t.n, t.elem.leanName() }),
        }
    }
};

pub const BinOp = enum {
    add,
    sub,
    mul,
    div,
    rem,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    log_and,
    log_or,
    min,
    max,

    pub fn leanName(self: BinOp) S {
        return switch (self) {
            .add => ".add",
            .sub => ".sub",
            .mul => ".mul",
            .div => ".div",
            .rem => ".rem",
            .bit_and => ".bitAnd",
            .bit_or => ".bitOr",
            .bit_xor => ".bitXor",
            .shl => ".shl",
            .shr => ".shr",
            .eq => ".eq",
            .ne => ".ne",
            .lt => ".lt",
            .le => ".le",
            .gt => ".gt",
            .ge => ".ge",
            .log_and => ".logAnd",
            .log_or => ".logOr",
            .min => ".min",
            .max => ".max",
        };
    }
};

pub const UnOp = enum {
    neg,
    log_not,
    bit_not,
    abs,
    sqrt,
    rsqrt_precise,
    exp_precise,
    exp_fast,
    exp2,
    log,
    log1p,
    tanh,
    cos_fast,
    sin_fast,
    rint,

    pub fn leanName(self: UnOp) S {
        return switch (self) {
            .neg => ".neg",
            .log_not => ".logNot",
            .bit_not => ".bitNot",
            .abs => ".abs",
            .sqrt => ".sqrt",
            .rsqrt_precise => ".rsqrtPrecise",
            .exp_precise => ".expPrecise",
            .exp_fast => ".expFast",
            .exp2 => ".exp2",
            .log => ".log",
            .log1p => ".log1p",
            .tanh => ".tanh",
            .cos_fast => ".cosFast",
            .sin_fast => ".sinFast",
            .rint => ".rint",
        };
    }
};

/// Allowlisted shared-opaque hardware primitives (zero numeric axioms).
/// Two units are equal at a primitive iff both apply the exact same primitive
/// to equal argument terms.
pub const OpaquePrim = enum {
    simd_sum,
    simd_max,
    simd_min,
    simd_shuffle_down,
    simd_shuffle_xor,
    simd_broadcast,
    threadgroup_barrier,
    mpp_matmul2d,
    mpp_matmul2d_int8,

    pub fn arity(self: OpaquePrim) usize {
        return switch (self) {
            .simd_sum, .simd_max, .simd_min, .threadgroup_barrier => 1,
            .simd_shuffle_down, .simd_shuffle_xor, .simd_broadcast => 2,
            .mpp_matmul2d => 8,
            .mpp_matmul2d_int8 => 6,
        };
    }

    pub fn leanName(self: OpaquePrim) S {
        return switch (self) {
            .simd_sum => ".simdSum",
            .simd_max => ".simdMax",
            .simd_min => ".simdMin",
            .simd_shuffle_down => ".simdShuffleDown",
            .simd_shuffle_xor => ".simdShuffleXor",
            .simd_broadcast => ".simdBroadcast",
            .threadgroup_barrier => ".threadgroupBarrier",
            .mpp_matmul2d => ".mppMatmul2d",
            .mpp_matmul2d_int8 => ".mppMatmul2dInt8",
        };
    }

    pub fn fromName(name: S) ?OpaquePrim {
        if (std.mem.eql(u8, name, "simd_sum")) return .simd_sum;
        if (std.mem.eql(u8, name, "simd_max")) return .simd_max;
        if (std.mem.eql(u8, name, "simd_min")) return .simd_min;
        if (std.mem.eql(u8, name, "simd_shuffle_down")) return .simd_shuffle_down;
        if (std.mem.eql(u8, name, "simd_shuffle_xor")) return .simd_shuffle_xor;
        if (std.mem.eql(u8, name, "simd_broadcast")) return .simd_broadcast;
        if (std.mem.eql(u8, name, "threadgroup_barrier")) return .threadgroup_barrier;
        if (std.mem.eql(u8, name, "mpp_matmul2d")) return .mpp_matmul2d;
        if (std.mem.eql(u8, name, "mpp_matmul2d_int8")) return .mpp_matmul2d_int8;
        return null;
    }
};

pub const Expr = union(enum) {
    param: struct { name: S, ty: Ty },
    local: struct { name: S, ty: Ty },
    const_int: struct { value: i64, ty: ScalarTy },
    const_float: struct { literal: S, ty: ScalarTy },
    const_bool: bool,
    load: struct { buf: S, idx: *const Expr, ty: Ty },
    un_op: struct { op: UnOp, ty: Ty, arg: *const Expr },
    bin_op: struct { op: BinOp, ty: Ty, lhs: *const Expr, rhs: *const Expr },
    fma: struct { ty: Ty, a: *const Expr, b: *const Expr, c: *const Expr },
    cast: struct { from_ty: Ty, to_ty: Ty, is_implicit: bool, arg: *const Expr },
    select: struct { ty: Ty, cond: *const Expr, then_val: *const Expr, else_val: *const Expr },
    prim: struct { prim: OpaquePrim, ty: Ty, args: []const *const Expr },

    pub fn writeLean(self: *const Expr, w: *std.Io.Writer) anyerror!void {
        switch (self.*) {
            .param => |p| {
                try w.print("(Expr.param \"{s}\" ", .{p.name});
                try p.ty.writeLean(w);
                try w.writeByte(')');
            },
            .local => |l| {
                try w.print("(Expr.local \"{s}\" ", .{l.name});
                try l.ty.writeLean(w);
                try w.writeByte(')');
            },
            .const_int => |c| {
                if (c.value < 0) {
                    try w.print("(Expr.constInt ({d}) {s})", .{ c.value, c.ty.leanName() });
                } else {
                    try w.print("(Expr.constInt {d} {s})", .{ c.value, c.ty.leanName() });
                }
            },
            .const_float => |c| try w.print("(Expr.constFloat \"{s}\" {s})", .{ c.literal, c.ty.leanName() }),
            .const_bool => |b| try w.print("(Expr.constBool {s})", .{if (b) "true" else "false"}),
            .load => |ld| {
                try w.print("(Expr.load \"{s}\" ", .{ld.buf});
                try ld.idx.writeLean(w);
                try w.writeByte(' ');
                try ld.ty.writeLean(w);
                try w.writeByte(')');
            },
            .un_op => |u| {
                try w.print("(Expr.unOp {s} ", .{u.op.leanName()});
                try u.ty.writeLean(w);
                try w.writeByte(' ');
                try u.arg.writeLean(w);
                try w.writeByte(')');
            },
            .bin_op => |b| {
                try w.print("(Expr.binOp {s} ", .{b.op.leanName()});
                try b.ty.writeLean(w);
                try w.writeByte(' ');
                try b.lhs.writeLean(w);
                try w.writeByte(' ');
                try b.rhs.writeLean(w);
                try w.writeByte(')');
            },
            .fma => |f| {
                try w.writeAll("(Expr.fma ");
                try f.ty.writeLean(w);
                try w.writeByte(' ');
                try f.a.writeLean(w);
                try w.writeByte(' ');
                try f.b.writeLean(w);
                try w.writeByte(' ');
                try f.c.writeLean(w);
                try w.writeByte(')');
            },
            .cast => |c| {
                try w.writeAll("(Expr.cast ");
                try c.from_ty.writeLean(w);
                try w.writeByte(' ');
                try c.to_ty.writeLean(w);
                try w.print(" {s} ", .{if (c.is_implicit) "true" else "false"});
                try c.arg.writeLean(w);
                try w.writeByte(')');
            },
            .select => |sel| {
                try w.writeAll("(Expr.select ");
                try sel.ty.writeLean(w);
                try w.writeByte(' ');
                try sel.cond.writeLean(w);
                try w.writeByte(' ');
                try sel.then_val.writeLean(w);
                try w.writeByte(' ');
                try sel.else_val.writeLean(w);
                try w.writeByte(')');
            },
            .prim => |pr| {
                if (pr.args.len != pr.prim.arity()) return Error.InvalidPrimitiveArity;
                try w.print("(Expr.prim {s} ", .{pr.prim.leanName()});
                try pr.ty.writeLean(w);
                try w.writeAll(" [");
                for (pr.args, 0..) |arg, i| {
                    if (i > 0) try w.writeAll(", ");
                    try arg.writeLean(w);
                }
                try w.writeAll("])");
            },
        }
    }
};

pub const UnverifiedSite = struct {
    node_kind: S,
    file: S,
    line: u32,
};

pub const Stmt = union(enum) {
    let_local: struct { name: S, ty: Ty, init: *const Expr },
    assign_local: struct { name: S, ty: Ty, value: *const Expr },
    store_mem: struct { buf: S, idx: *const Expr, ty: Ty, value: *const Expr },
    ite: struct { cond: *const Expr, then_body: []const Stmt, else_body: []const Stmt },
    bounded_for: struct {
        ivar: S,
        start: *const Expr,
        stop: *const Expr,
        step: *const Expr,
        body: []const Stmt,
    },
    barrier: S,
    ret: *const Expr,
    unverified: UnverifiedSite,

    pub fn writeLean(self: Stmt, w: *std.Io.Writer) anyerror!void {
        switch (self) {
            .let_local => |s| {
                try w.print("(Stmt.letLocal \"{s}\" ", .{s.name});
                try s.ty.writeLean(w);
                try w.writeByte(' ');
                try s.init.writeLean(w);
                try w.writeByte(')');
            },
            .assign_local => |s| {
                try w.print("(Stmt.assignLocal \"{s}\" ", .{s.name});
                try s.ty.writeLean(w);
                try w.writeByte(' ');
                try s.value.writeLean(w);
                try w.writeByte(')');
            },
            .store_mem => |s| {
                try w.print("(Stmt.storeMem \"{s}\" ", .{s.buf});
                try s.idx.writeLean(w);
                try w.writeByte(' ');
                try s.ty.writeLean(w);
                try w.writeByte(' ');
                try s.value.writeLean(w);
                try w.writeByte(')');
            },
            .ite => |s| {
                try w.writeAll("(Stmt.ite ");
                try s.cond.writeLean(w);
                try w.writeByte(' ');
                try writeStmtListLean(s.then_body, w);
                try w.writeByte(' ');
                try writeStmtListLean(s.else_body, w);
                try w.writeByte(')');
            },
            .bounded_for => |s| {
                try w.print("(Stmt.boundedFor \"{s}\" ", .{s.ivar});
                try s.start.writeLean(w);
                try w.writeByte(' ');
                try s.stop.writeLean(w);
                try w.writeByte(' ');
                try s.step.writeLean(w);
                try w.writeByte(' ');
                try writeStmtListLean(s.body, w);
                try w.writeByte(')');
            },
            .barrier => |scope| try w.print("(Stmt.barrier \"{s}\")", .{scope}),
            .ret => |val| {
                try w.writeAll("(Stmt.ret ");
                try val.writeLean(w);
                try w.writeByte(')');
            },
            .unverified => return Error.UnverifiedUnit,
        }
    }
};

pub fn writeStmtListLean(stmts: []const Stmt, w: *std.Io.Writer) anyerror!void {
    try w.writeByte('[');
    for (stmts, 0..) |st, i| {
        if (i > 0) try w.writeAll(", ");
        try st.writeLean(w);
    }
    try w.writeByte(']');
}

pub const ParamDecl = struct {
    name: S,
    ty: Ty,
};

pub const UnitIR = struct {
    name: S,
    params: []const ParamDecl,
    body: []const Stmt,

    pub fn collectUnverified(self: *const UnitIR, a: Allocator, out: *std.ArrayList(UnverifiedSite)) Allocator.Error!void {
        try collectStmtUnverified(a, self.body, out);
    }

    pub fn isVerified(self: *const UnitIR, a: Allocator) Allocator.Error!bool {
        var sites: std.ArrayList(UnverifiedSite) = .empty;
        try self.collectUnverified(a, &sites);
        return sites.items.len == 0;
    }

    /// Emit canonical Lean 4 `UnitDef` for this whole unit.
    /// Fails closed with `Error.UnverifiedUnit` if any unverified site exists.
    pub fn emitLean(self: *const UnitIR, a: Allocator, w: *std.Io.Writer) anyerror!void {
        var sites: std.ArrayList(UnverifiedSite) = .empty;
        try self.collectUnverified(a, &sites);
        if (sites.items.len > 0) return Error.UnverifiedUnit;

        try w.print("def {s} : UnitDef where\n", .{self.name});
        try w.print("  name := \"{s}\"\n", .{self.name});
        try w.writeAll("  params := [");
        for (self.params, 0..) |p, i| {
            if (i > 0) try w.writeAll(", ");
            try w.print("(\"{s}\", ", .{p.name});
            try p.ty.writeLean(w);
            try w.writeByte(')');
        }
        try w.writeAll("]\n  body := ");
        try writeStmtListLean(self.body, w);
        try w.writeByte('\n');
    }

    /// Emit deterministic `unverified(node, file, line)` diagnostic lines.
    pub fn emitUnverifiedDiagnostics(self: *const UnitIR, a: Allocator, w: *std.Io.Writer) anyerror!usize {
        var sites: std.ArrayList(UnverifiedSite) = .empty;
        try self.collectUnverified(a, &sites);
        for (sites.items) |site| {
            try w.print("unverified({s}, {s}:{d})\n", .{ site.node_kind, site.file, site.line });
        }
        return sites.items.len;
    }

    /// Compute SHA-256 hex digest of the canonical normalized unit representation.
    pub fn unitHashSha256(self: *const UnitIR, a: Allocator) anyerror![64]u8 {
        var buf = std.Io.Writer.Allocating.init(a);
        try self.emitLean(a, &buf.writer);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(buf.written(), &digest, .{});
        return std.fmt.bytesToHex(digest, .lower);
    }
};

fn collectStmtUnverified(a: Allocator, stmts: []const Stmt, out: *std.ArrayList(UnverifiedSite)) Allocator.Error!void {
    for (stmts) |st| {
        switch (st) {
            .unverified => |u| try out.append(a, u),
            .ite => |s| {
                try collectStmtUnverified(a, s.then_body, out);
                try collectStmtUnverified(a, s.else_body, out);
            },
            .bounded_for => |s| try collectStmtUnverified(a, s.body, out),
            else => {},
        }
    }
}

pub fn makePrimExpr(a: Allocator, prim_name: S, ty: Ty, args: []const *const Expr) Error!*const Expr {
    const prim = OpaquePrim.fromName(prim_name) orelse return Error.UnknownPrimitive;
    if (args.len != prim.arity()) return Error.InvalidPrimitiveArity;
    const node = try a.create(Expr);
    node.* = .{ .prim = .{ .prim = prim, .ty = ty, .args = args } };
    return node;
}
