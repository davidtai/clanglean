// Shared Clang-JSON AST library for C, C++, Objective-C, and Metal frontends.
// Preserves operand order in a Lean algebra with fields add/sub/mul/div.
// Whole-unit node accounting is fail-closed: any node not consumed by a rule
// (outside transparent containers) yields `unverified(node_kind, line)`.
const std = @import("std");

pub fn arithmetic(allocator: std.mem.Allocator, node: anytype, comptime lower: anytype) ![]const u8 {
    const special = std.mem.eql(u8, node.kind, "CXXOperatorCallExpr");
    if (!special and !std.mem.eql(u8, node.kind, "BinaryOperator")) return error.UnsupportedNode;
    const start: usize = @intFromBool(special);
    if (node.children.len != start + 2) return error.Arity;
    const args = node.children[start..];
    const sym = if (special) node.children[0].name else node.op;
    const node_ty: S = if (@hasField(@TypeOf(node), "ty")) node.ty else "";
    const field = typedBinaryOperator(sym, node_ty, "", "") catch |err| switch (err) {
        error.AmbiguousOperandType, error.MixedOperandTypes => return error.UnsupportedOperator,
        else => return err,
    };
    return std.fmt.allocPrint(allocator, "(op.{s} {s} {s})", .{ field, lower(args[0]), lower(args[1]) });
}

fn operator(sym: S) !S {
    for ([_][3][]const u8{
        .{ "+", "operator+", "add" },
        .{ "-", "operator-", "sub" },
        .{ "*", "operator*", "mul" },
        .{ "/", "operator/", "div" },
    }) |p| {
        if (std.mem.eql(u8, sym, p[0]) or std.mem.eql(u8, sym, p[1]))
            return p[2];
    }
    return error.UnsupportedOperator;
}

const TypeClass = enum { float, unsigned_int, signed_int, unknown };

fn classifyType(raw: S) TypeClass {
    var t = std.mem.trim(u8, raw, " \t");
    while (true) {
        const prev = t;
        for ([_]S{ "const ", "volatile ", "device ", "thread ", "constant ", "threadgroup " }) |q| {
            if (std.mem.startsWith(u8, t, q)) t = std.mem.trimStart(u8, t[q.len..], " \t");
        }
        if (t.len == prev.len) break;
    }
    for ([_]S{ "float", "half", "bfloat", "bfloat16_t", "double", "float2", "float4", "half2", "half4", "bfloat2", "bfloat4" }) |f| {
        if (eq(t, f)) return .float;
    }
    for ([_]S{ "uint", "unsigned int", "unsigned short", "unsigned char", "unsigned long", "ushort", "uchar", "ulong", "size_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t" }) |u| {
        if (eq(t, u)) return .unsigned_int;
    }
    for ([_]S{ "int", "short", "char", "long", "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t" }) |i| {
        if (eq(t, i)) return .signed_int;
    }
    return .unknown;
}

fn typedBinaryOperator(sym: S, res_ty: S, lhs_ty: S, rhs_ty: S) !S {
    const res_cls = classifyType(if (res_ty.len != 0) res_ty else lhs_ty);
    const lhs_cls = if (lhs_ty.len != 0) classifyType(lhs_ty) else res_cls;
    const rhs_cls = if (rhs_ty.len != 0) classifyType(rhs_ty) else res_cls;
    if (eq(sym, ">>") or eq(sym, "operator>>")) {
        return switch (lhs_cls) {
            .unsigned_int => "shr_u",
            .signed_int => "shr_s",
            .float, .unknown => error.AmbiguousOperandType,
        };
    }
    if (eq(sym, "%") or eq(sym, "operator%") or eq(sym, "%=")) {
        if (lhs_cls != rhs_cls) return error.MixedOperandTypes;
        return switch (res_cls) {
            .unsigned_int => "mod_u",
            .signed_int => "mod_s",
            .float, .unknown => error.AmbiguousOperandType,
        };
    }
    if (eq(sym, "/") or eq(sym, "operator/") or eq(sym, "/=")) {
        if (lhs_cls != rhs_cls) return error.MixedOperandTypes;
        return switch (res_cls) {
            .float => "div",
            .unsigned_int => "div_u",
            .signed_int => "div_s",
            .unknown => error.AmbiguousOperandType,
        };
    }
    return exprOperator(sym);
}

fn compoundOperator(sym: S, res_ty: S, lhs_ty: S, rhs_ty: S) !S {
    if (eq(sym, "+=")) return "add";
    if (eq(sym, "-=")) return "sub";
    if (eq(sym, "*=")) return "mul";
    if (eq(sym, "/=")) return typedBinaryOperator("/=", res_ty, lhs_ty, rhs_ty);
    return error.InvalidRule;
}

fn exprOperator(sym: S) !S {
    for ([_][2][]const u8{
        .{ "==", "eq" },   .{ "!=", "ne" },   .{ "<", "lt" },    .{ "<=", "le" },
        .{ ">", "gt" },    .{ ">=", "ge" },   .{ "&&", "and_" }, .{ "||", "or_" },
        .{ "&", "bitAnd" }, .{ "|", "bitOr" }, .{ "^", "bitXor" }, .{ "<<", "shl" },
    }) |p| {
        if (std.mem.eql(u8, sym, p[0])) return p[1];
    }
    return operator(sym);
}

const S = []const u8;
const Allocator = std.mem.Allocator;
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

pub const Unverified = struct { kind: S = "", line: u32 = 0 };
pub const Consumed = std.AutoHashMapUnmanaged(*const Node, void);

pub fn lineOf(source: S, offset: usize) u32 {
    var line: u32 = 1;
    for (source[0..@min(offset, source.len)]) |ch| if (ch == '\n') {
        line += 1;
    };
    return line;
}

fn rejectNode(n: Node, diag: ?*Unverified, source: S, err: anyerror) anyerror {
    if (diag) |u| u.* = .{ .kind = n.kind, .line = lineOf(source, n.start) };
    return err;
}

pub fn isControlFlow(kind: S) bool {
    return eq(kind, "IfStmt") or eq(kind, "ForStmt") or eq(kind, "WhileStmt") or
        eq(kind, "DoStmt") or eq(kind, "SwitchStmt") or eq(kind, "CaseStmt") or
        eq(kind, "DefaultStmt") or eq(kind, "LabelStmt") or eq(kind, "CXXThrowExpr") or
        eq(kind, "CXXTryStmt") or eq(kind, "CXXForRangeStmt") or eq(kind, "ConditionalOperator") or
        eq(kind, "GotoStmt") or eq(kind, "IndirectGotoStmt") or eq(kind, "ReturnStmt") or
        eq(kind, "BreakStmt") or eq(kind, "ContinueStmt");
}

fn unwrapCallee(n: Node) Node {
    var a = n;
    while (a.is("ImplicitCastExpr") and a.children.len == 1) a = a.children[0];
    return a;
}

pub const Node = struct {
    kind: S,
    op: S = "",
    name: S = "",
    ty: S = "",
    value: S = "",
    selector: S = "",
    start: usize = 0,
    stop: usize = 0,
    children: []const Node = &.{},

    pub fn is(n: Node, k: S) bool {
        return eq(n.kind, k);
    }

    pub fn text(n: Node, source: S) !S {
        if (n.stop <= n.start or n.stop > source.len) return error.InvalidSpan;
        return source[n.start..n.stop];
    }

    pub fn only(n: Node) !Node {
        if (n.children.len != 1) return error.Arity;
        return n.children[0];
    }

    // Transparent expression wrappers only: ParenExpr per the node-accounting
    // no-op list. No implicit cast or temporary wrapper is ever stripped.
    pub fn strip(n: Node) !Node {
        var a = n;
        while (a.is("ParenExpr")) a = try a.only();
        return a;
    }

    pub fn sides(n: Node, op: S) ![]const Node {
        const a = try n.strip();
        if (!a.is("BinaryOperator") or !eq(a.op, op) or a.children.len != 2) return error.InvalidBinary;
        return a.children;
    }

    pub fn int(n: Node) !u32 {
        const a = try n.strip();
        if (!a.is("IntegerLiteral")) return error.ExpectedInteger;
        return std.fmt.parseInt(u32, a.value, 10);
    }

    pub fn findVarDecl(n: *const Node, name: S, found: *?*const Node) !void {
        if (n.is("VarDecl") and eq(n.name, name)) {
            if (found.* != null) return error.DuplicateBinding;
            found.* = n;
        }
        for (n.children) |*c| try c.findVarDecl(name, found);
    }

    pub fn emitNumbers(n: Node, out: *std.Io.Writer, name: S) !void {
        try out.print("def {s} : List Nat := [", .{name});
        for (n.children, 0..) |v, i| try out.print("{s}{d}", .{ if (i == 0) @as(S, "") else ", ", try v.int() });
        try out.writeAll("]\n");
    }

    pub fn collectCalls(n: Node, a: Allocator, out: *std.ArrayList(S)) !void {
        if ((n.is("CallExpr") or n.is("CXXMemberCallExpr")) and n.children.len >= 1) {
            const callee = unwrapCallee(n.children[0]);
            if (callee.name.len != 0) try out.append(a, callee.name);
        }
        for (n.children) |c| try c.collectCalls(a, out);
    }
};

// Whole-unit accounting walk: every statement/expression/declaration inside the
// targeted declaration must be consumed by a rule or feature, be a transparent
// container whose children are all consumed, or fail with `error.UnverifiedNode`.
pub fn audit(consumed: *const Consumed, n: *const Node, source: S, diag: ?*Unverified) anyerror!void {
    if (consumed.contains(n)) return;
    if (n.is("FunctionDecl") or n.is("CXXMethodDecl")) {
        for (n.children) |*c| {
            if (c.is("ParmVarDecl")) continue;
            try audit(consumed, c, source, diag);
        }
        return;
    }
    if (n.is("CompoundStmt") or n.is("DeclStmt") or n.is("ParenExpr")) {
        for (n.children) |*c| try audit(consumed, c, source, diag);
        return;
    }
    if (n.is("NullStmt")) return;
    return rejectNode(n.*, diag, source, error.UnverifiedNode);
}

pub const Reductions = struct {
    accumulator: S,
    callee: S,
    out: *std.Io.Writer,
    count: *usize,
    allocator: Allocator,
    source: S = "",
    consumed: ?*Consumed = null,
    unverified: ?*Unverified = null,

    pub fn collect(run: Reductions, n: *const Node) anyerror!void {
        if (isControlFlow(n.kind)) return rejectNode(n.*, run.unverified, run.source, error.UnverifiedNode);
        if (n.is("CompoundAssignOperator") and eq(n.op, "+=")) {
            if (n.children.len != 2) return rejectNode(n.*, run.unverified, run.source, error.Arity);
            const lhs = n.children[0].strip() catch |err| return rejectNode(n.*, run.unverified, run.source, err);
            const v = n.children[1].strip() catch |err| return rejectNode(n.*, run.unverified, run.source, err);
            if (eq(lhs.name, run.accumulator) and v.is("CallExpr")) {
                if (v.children.len != 3) return rejectNode(n.*, run.unverified, run.source, error.InvalidReduction);
                const callee = v.children[0].strip() catch |err| return rejectNode(n.*, run.unverified, run.source, err);
                const arg0 = v.children[1].strip() catch |err| return rejectNode(n.*, run.unverified, run.source, err);
                if (!eq(callee.name, run.callee) or !eq(arg0.name, run.accumulator))
                    return rejectNode(n.*, run.unverified, run.source, error.InvalidReduction);
                const dist = v.children[2].int() catch |err| return rejectNode(n.*, run.unverified, run.source, err);
                try run.out.print("{s}{d}", .{ if (run.count.* == 0) @as(S, "") else ", ", dist });
                run.count.* += 1;
                if (run.consumed) |c| try c.put(run.allocator, n, {});
            }
        }
        for (n.children) |*c| try run.collect(c);
    }
};

pub fn parse(a: Allocator, row: S, source: S) !Node {
    const n = try std.json.parseFromSliceLeaky(Node, a, row, .{});
    _ = try n.text(source);
    if (n.kind.len == 0 or n.name.len == 0) return error.MissingDeclaration;
    return n;
}

pub fn predicate(a: Allocator, node: Node, comptime atom: anytype) !S {
    const n = try node.strip();
    if (n.is("UnaryOperator") and eq(n.op, "!"))
        return std.fmt.allocPrint(a, "(!{s})", .{try predicate(a, try n.only(), atom)});
    if (n.is("BinaryOperator") and (eq(n.op, "&&") or eq(n.op, "||"))) {
        const args = try n.sides(n.op);
        return std.fmt.allocPrint(a, "({s} {s} {s})", .{ try predicate(a, args[0], atom), n.op, try predicate(a, args[1], atom) });
    }
    return atom(n);
}

pub const Call = struct { name: S, arity: usize, field: S };
pub const Rule = struct {
    lhs: S,
    op: S,
    name: S,
    args: S,
    count: usize = 1,
};

pub fn rule(lhs: S, op: S, name: S, args: S) Rule {
    return .{ .lhs = lhs, .op = op, .name = name, .args = args };
}

fn validRuleOp(op: S) bool {
    return eq(op, "init") or eq(op, "=") or eq(op, "+=") or eq(op, "-=") or eq(op, "*=") or eq(op, "/=");
}

pub fn compactSource(a: Allocator, source: S, n: Node) !S {
    const raw = try n.text(source);
    var out: std.ArrayList(u8) = .empty;
    for (raw) |ch| if (!std.ascii.isWhitespace(ch)) {
        try out.append(a, ch);
    };
    return out.items;
}

fn isExplicitCast(n: Node) bool {
    return n.is("CStyleCastExpr") or
        n.is("CXXStaticCastExpr") or
        n.is("CXXFunctionalCastExpr") or
        n.is("CXXReinterpretCastExpr") or
        n.is("CXXConstCastExpr") or
        n.is("CXXUnresolvedConstructExpr");
}

pub const Context = struct {
    allocator: Allocator,
    source: S,
    /// Explicit leaf bindings. No trusted projection mode: an empty table denies every leaf.
    leaves: []const [2]S = &.{},
    spellings: []const [2]S = &.{},
    casts: []const [2]S = &.{},
    calls: []const Call = &.{},
    record: ?*const fn (usize, usize, S) void = null,
    consumed: ?*Consumed = null,
    unverified: ?*Unverified = null,

    fn compact(ctx: Context, n: Node) !S {
        return compactSource(ctx.allocator, ctx.source, n);
    }

    fn apply(ctx: Context, field: S, v: S) !S {
        return std.fmt.allocPrint(ctx.allocator, "(op.{s} {s})", .{ field, v });
    }

    fn bad(ctx: Context, n: Node, err: anyerror) anyerror {
        return rejectNode(n, ctx.unverified, ctx.source, err);
    }

    fn leaf(ctx: Context, n: Node, fallback: S) anyerror!S {
        const raw = ctx.compact(n) catch |err| return ctx.bad(n, err);
        if (n.is("DeclRefExpr") and !eq(raw, n.name)) return ctx.bad(n, error.UnknownLeaf);
        if (n.is("ArraySubscriptExpr") and (!std.mem.startsWith(u8, raw, fallback) or raw.len <= fallback.len or raw[fallback.len] != '['))
            return ctx.bad(n, error.UnknownLeaf);
        var found: ?S = null;
        for (ctx.leaves) |entry| {
            if (!eq(entry[0], raw)) continue;
            if (found != null) return ctx.bad(n, error.DuplicateLeaf);
            found = entry[1];
        }
        if (found) |term| return term;
        if (n.is("ArraySubscriptExpr")) return ctx.bad(n, error.UnverifiedNode);
        return ctx.bad(n, error.UnknownLeaf);
    }

    fn cast(ctx: Context, n: Node) anyerror!S {
        const missing = if (n.is("ImplicitCastExpr")) error.UnverifiedNode else error.UnsupportedCast;
        for (ctx.casts) |p| {
            if (!eq(n.ty, p[0])) continue;
            const inner = n.only() catch |err| return ctx.bad(n, if (n.is("ImplicitCastExpr")) error.UnverifiedNode else err);
            if (p[1].len == 0) return ctx.bad(n, missing);
            return ctx.apply(p[1], try ctx.expr(inner));
        }
        return ctx.bad(n, missing);
    }

    fn call(ctx: Context, n: Node) anyerror!S {
        if (n.children.len < 2) return ctx.bad(n, error.Arity);
        const callee = unwrapCallee(n.children[0]);
        if (!callee.is("DeclRefExpr")) return ctx.bad(n, error.UnverifiedNode);
        for (ctx.calls) |p| {
            if (!eq(callee.name, p.name) or n.children.len - 1 != p.arity) continue;
            if (p.field.len == 0) return ctx.bad(n, error.UnverifiedNode);
            var buf: std.ArrayList(u8) = .empty;
            try buf.appendSlice(ctx.allocator, "(op.");
            try buf.appendSlice(ctx.allocator, p.field);
            for (n.children[1..]) |arg| {
                try buf.append(ctx.allocator, ' ');
                try buf.appendSlice(ctx.allocator, try ctx.expr(arg));
            }
            try buf.append(ctx.allocator, ')');
            return buf.items;
        }
        return ctx.bad(n, error.UnverifiedNode);
    }

    pub fn expr(ctx: Context, node: Node) anyerror!S {
        const n = node.strip() catch |err| return ctx.bad(node, err);
        if (n.is("DeclRefExpr") and n.name.len != 0) return ctx.leaf(n, n.name);
        if (n.is("ArraySubscriptExpr")) {
            if (n.children.len != 2) return ctx.bad(n, error.Arity);
            const raw_base = n.children[0].strip() catch |err| return ctx.bad(n, err);
            const base = if (raw_base.is("ImplicitCastExpr") and raw_base.children.len == 1) unwrapCallee(raw_base) else raw_base;
            if (!base.is("DeclRefExpr") or base.name.len == 0) return ctx.bad(n, error.InvalidBase);
            return ctx.leaf(n, base.name);
        }
        if (n.is("MemberExpr") or n.is("CXXMemberCallExpr") or n.is("MetalAsTypeCastExpr")) {
            const raw = ctx.compact(n) catch |err| return ctx.bad(n, err);
            for (ctx.spellings) |p| if (eq(raw, p[0])) return p[1];
            return ctx.bad(n, error.UnverifiedNode);
        }
        if (n.is("ImplicitCastExpr") or isExplicitCast(n)) return ctx.cast(n);
        if (n.is("CallExpr")) return ctx.call(n);
        if (n.is("CompoundAssignOperator")) {
            if (n.children.len != 2) return ctx.bad(n, error.Arity);
            const field = compoundOperator(n.op, n.ty, n.children[0].ty, n.children[1].ty) catch |err| return ctx.bad(n, err);
            const lhs = try ctx.expr(n.children[0]);
            const rhs = try ctx.expr(n.children[1]);
            return std.fmt.allocPrint(ctx.allocator, "(op.{s} {s} {s})", .{ field, lhs, rhs });
        }
        if (n.is("BinaryOperator") or n.is("CXXOperatorCallExpr")) {
            const offset: usize = @intFromBool(n.is("CXXOperatorCallExpr"));
            if (n.children.len != offset + 2) return ctx.bad(n, error.Arity);
            const symbol = if (offset == 1) blk: {
                const callee = n.children[0].strip() catch |err| return ctx.bad(n, err);
                break :blk callee.name;
            } else n.op;
            const field = typedBinaryOperator(symbol, n.ty, n.children[offset].ty, n.children[offset + 1].ty) catch |err| return ctx.bad(n, err);
            const lhs = try ctx.expr(n.children[offset]);
            const rhs = try ctx.expr(n.children[offset + 1]);
            return std.fmt.allocPrint(ctx.allocator, "(op.{s} {s} {s})", .{ field, lhs, rhs });
        }
        return ctx.bad(n, error.UnverifiedNode);
    }

    const Result = struct { seen: usize = 0, term: ?S = null };

    fn site(ctx: Context, n: *const Node, r: Rule, result: *Result, is_init: bool) anyerror!void {
        const rhs = if (is_init) blk: {
            if (n.children.len == 0) return ctx.bad(n.*, error.Arity);
            break :blk n.children[n.children.len - 1];
        } else n.children[1];
        const inner = rhs.strip() catch |err| return ctx.bad(rhs, err);
        var term = try ctx.expr(rhs);
        const compound_field: ?S = if (eq(r.op, "+=") or eq(r.op, "-=") or eq(r.op, "*=") or eq(r.op, "/="))
            compoundOperator(r.op, n.ty, n.children[0].ty, n.children[1].ty) catch |err| return ctx.bad(n.*, err)
        else
            null;
        if (compound_field) |field| {
            const lhs_term = try ctx.expr(n.children[0]);
            term = try std.fmt.allocPrint(ctx.allocator, "(op.{s} {s} {s})", .{ field, lhs_term, term });
        }
        if (result.term) |old| if (!eq(old, term)) return error.InconsistentSites;
        const site_node = if (compound_field != null) n else &inner;
        _ = site_node.text(ctx.source) catch |err| return ctx.bad(site_node.*, err);
        if (ctx.record) |record| record(site_node.start, site_node.stop, r.name);
        if (ctx.consumed) |c| try c.put(ctx.allocator, n, {});
        result.term = term;
        result.seen += 1;
    }

    fn visit(ctx: Context, n: *const Node, r: Rule, result: *Result) anyerror!void {
        for (n.children) |*c| try ctx.visit(c, r, result);
        if (eq(r.op, "init")) {
            if (n.is("VarDecl") and eq(n.name, r.lhs)) return ctx.site(n, r, result, true);
            return;
        }
        if (!eq(n.op, r.op)) return;
        if (n.children.len != 2) return ctx.bad(n.*, error.Arity);
        const left = ctx.compact(n.children[0]) catch |err| return ctx.bad(n.*, err);
        if (!eq(left, r.lhs)) return;
        return ctx.site(n, r, result, false);
    }

    pub fn terms(ctx: Context, out: *std.Io.Writer, root: *const Node, rules: []const Rule) !void {
        var local_consumed: Consumed = .empty;
        var active = ctx;
        if (active.consumed == null) active.consumed = &local_consumed;
        for (rules) |r| {
            if (!validRuleOp(r.op) or r.count == 0) return error.InvalidRule;
            var result: Result = .{};
            try active.visit(root, r, &result);
            if (result.seen != r.count) return error.SiteCount;
            try out.print("def {s} (op : Arithmetic α) ({s} : α) := {s}\n", .{ r.name, r.args, result.term.? });
        }
        if (ctx.consumed == null) try audit(&local_consumed, root, ctx.source, ctx.unverified);
    }
};
