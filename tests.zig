const std = @import("std");
const c = @import("root.zig");
const arithmetic = c.arithmetic;
const N = c.Node;
const S = []const u8;
const expect = std.testing.expectEqualStrings;
const rejects = std.testing.expectError;

const LiteNode = struct {
    kind: []const u8 = "DeclRefExpr",
    op: []const u8 = "",
    name: []const u8 = "",
    children: []const LiteNode = &.{},
};
fn leaf(node: LiteNode) []const u8 {
    return node.name;
}

test "ordinary and overloaded arithmetic preserve operand order" {
    const heap = std.testing.allocator;
    const args = [_]LiteNode{ .{ .name = "operator-" }, .{ .name = "x" }, .{ .name = "y" } };
    try rejects(error.UnsupportedNode, arithmetic(heap, args[0], leaf));
    var n = LiteNode{ .kind = "BinaryOperator", .op = "-", .children = args[1..] };
    const term = try arithmetic(heap, n, leaf);
    defer heap.free(term);
    try expect("(op.sub x y)", term);
    n.op = "%";
    try rejects(error.UnsupportedOperator, arithmetic(heap, n, leaf));
    n.kind = "CXXOperatorCallExpr";
    try rejects(error.Arity, arithmetic(heap, n, leaf));
    n.children = &args;
    const overloaded = try arithmetic(heap, n, leaf);
    defer heap.free(overloaded);
    try expect(term, overloaded);
}

fn ref(name: S) N {
    return .{ .kind = "DeclRefExpr", .name = name, .stop = 1 };
}
fn bin(op: S, children: []const N) N {
    return .{ .kind = "BinaryOperator", .op = op, .children = children, .stop = 1 };
}
fn span(src: S, sub: S, node: N) N {
    const i = std.mem.indexOf(u8, src, sub) orelse @panic("missing substring");
    var n = node;
    n.start = i;
    n.stop = i + sub.len;
    return n;
}
fn sref(src: S, name: S) N {
    return span(src, name, .{ .kind = "DeclRefExpr", .name = name });
}
fn atom(n: N) !S {
    if (!n.is("DeclRefExpr")) return error.UnknownAtom;
    return n.name;
}
const a = ref("a");
const b = ref("b");
const one: N = .{ .kind = "IntegerLiteral", .value = "1" };

test "X11 implicit and explicit casts require typed non-empty rules" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const ctx: c.Context = .{
        .allocator = alloc,
        .source = "a",
        .leaves = &.{.{ "a", "a" }},
        .casts = &.{ .{ "half", "H" }, .{ "float", "F" } },
    };
    const implicit: N = .{ .kind = "ImplicitCastExpr", .ty = "half", .children = &.{a} };
    // On main ImplicitCastExpr was stripped and returned "a"; it must lower through the rule.
    try expect("(op.H a)", try ctx.expr(implicit));
    const explicit: N = .{ .kind = "CXXFunctionalCastExpr", .ty = "half", .children = &.{a} };
    try expect("(op.H a)", try ctx.expr(explicit));
    try rejects(error.UnsupportedCast, ctx.expr(.{ .kind = "CStyleCastExpr", .ty = "int", .children = &.{a} }));
    try rejects(error.Arity, ctx.expr(.{ .kind = "CXXFunctionalCastExpr", .ty = "half" }));
    // Unmatched implicit cast fails closed with unverified(ImplicitCastExpr, line).
    var u: c.Unverified = .{};
    const strict = c.Context{ .allocator = alloc, .source = "a", .leaves = &.{.{ "a", "a" }}, .casts = &.{.{ "half", "H" }}, .unverified = &u };
    try rejects(error.UnverifiedNode, strict.expr(.{ .kind = "ImplicitCastExpr", .ty = "double", .children = &.{a} }));
    try expect("ImplicitCastExpr", u.kind);
    try std.testing.expectEqual(@as(u32, 1), u.line);
    try rejects(error.UnverifiedNode, strict.expr(.{ .kind = "ImplicitCastExpr", .ty = "half" }));
    // Empty field on a cast rule is rejected instead of returning the inner term.
    const empty = c.Context{ .allocator = alloc, .source = "a", .leaves = &.{.{ "a", "a" }}, .casts = &.{.{ "float", "" }} };
    try rejects(error.UnsupportedCast, empty.expr(.{ .kind = "CStyleCastExpr", .ty = "float", .children = &.{a} }));
    try rejects(error.UnverifiedNode, empty.expr(.{ .kind = "ImplicitCastExpr", .ty = "float", .children = &.{a} }));
}

test "X12 leaves are explicit and preserve array subscript indices" {
    try std.testing.expect(@typeInfo(@FieldType(c.Context, "leaves")) == .pointer);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = "k[qi+j]k[qi+j+1]";
    const first: N = .{ .kind = "ArraySubscriptExpr", .start = 0, .stop = 7, .children = &.{ .{ .kind = "DeclRefExpr", .name = "k", .start = 0, .stop = 1 }, .{ .kind = "DeclRefExpr", .name = "qi", .start = 2, .stop = 4 } } };
    const second: N = .{ .kind = "ArraySubscriptExpr", .start = 7, .stop = 16, .children = &.{ .{ .kind = "DeclRefExpr", .name = "k", .start = 7, .stop = 8 }, .{ .kind = "DeclRefExpr", .name = "qi", .start = 9, .stop = 11 } } };
    const ctx = c.Context{
        .allocator = alloc,
        .source = src,
        .leaves = &.{ .{ "k[qi+j]", "v0" }, .{ "k[qi+j+1]", "v1" } },
    };
    // Main dropped the subscript index after the base name; both must stay distinct.
    try expect("v0", try ctx.expr(first));
    try expect("v1", try ctx.expr(second));
    const only_first = c.Context{ .allocator = alloc, .source = src, .leaves = &.{.{ "k[qi+j]", "v0" }} };
    try expect("v0", try only_first.expr(first));
    var u: c.Unverified = .{};
    const strict = c.Context{ .allocator = alloc, .source = src, .leaves = &.{.{ "k[qi+j]", "v0" }}, .unverified = &u };
    try rejects(error.UnverifiedNode, strict.expr(second));
}

test "X12 unmatched array subscript fails unverified and leaf errors stay strict" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = "x\nk[qi+j+1]k[qi+j]";
    const second: N = span(src, "k[qi+j+1]", .{ .kind = "ArraySubscriptExpr", .children = &.{ ref("k"), ref("qi") } });
    const first: N = span(src, "k[qi+j]", .{ .kind = "ArraySubscriptExpr", .children = &.{ ref("k"), ref("qi") } });
    var u: c.Unverified = .{};
    const strict = c.Context{
        .allocator = alloc,
        .source = src,
        .leaves = &.{.{ "k[qi+j]", "v0" }},
        .unverified = &u,
    };
    try rejects(error.UnverifiedNode, strict.expr(second));
    try expect("ArraySubscriptExpr", u.kind);
    try std.testing.expectEqual(@as(u32, 2), u.line);
    try rejects(error.UnknownLeaf, strict.expr(.{ .kind = "DeclRefExpr", .name = "b", .start = 0, .stop = 1 }));
    const deny_all = c.Context{ .allocator = alloc, .source = "b", .leaves = &.{.{ "a", "a" }} };
    try rejects(error.UnknownLeaf, deny_all.expr(.{ .kind = "DeclRefExpr", .name = "b", .start = 0, .stop = 1 }));
    // Real Clang wraps an array base in an array-to-pointer decay cast; the
    // full indexed spelling is still matched exactly against the leaf table.
    const decay_src = "k[qi+j+1]";
    const base_decay: N = .{ .kind = "ImplicitCastExpr", .ty = "float *", .children = &.{ref("k")} };
    const decayed: N = span(decay_src, "k[qi+j+1]", .{ .kind = "ArraySubscriptExpr", .children = &.{ base_decay, ref("qi") } });
    const decay_ctx = c.Context{ .allocator = alloc, .source = decay_src, .leaves = &.{.{ "k[qi+j+1]", "v1" }} };
    try expect("v1", try decay_ctx.expr(decayed));
    const dup = c.Context{ .allocator = alloc, .source = src, .leaves = &.{ .{ "k[qi+j]", "v0" }, .{ "k[qi+j]", "v1" } } };
    try rejects(error.DuplicateLeaf, dup.expr(first));
    try rejects(error.Arity, strict.expr(.{ .kind = "ArraySubscriptExpr" }));
    try rejects(error.InvalidBase, strict.expr(.{ .kind = "ArraySubscriptExpr", .children = &.{ one, a } }));
    try rejects(error.UnverifiedNode, strict.expr(.{ .kind = "MemberExpr", .start = 0, .stop = 1 }));
}

test "X13 calls preserve all arguments and reject empty fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var u: c.Unverified = .{};
    const ctx: c.Context = .{
        .allocator = alloc,
        .source = "a",
        .leaves = &.{.{ "a", "a" }, .{ "b", "b" }},
        .casts = &.{.{ "half", "H" }},
        .calls = &.{
            .{ .name = "sqrt", .arity = 1, .field = "sqrt" },
            .{ .name = "mix", .arity = 2, .field = "mix" },
            .{ .name = "bad", .arity = 1, .field = "" },
        },
        .unverified = &u,
    };
    const src = "a b";
    const ar = sref(src, "a");
    const br = sref(src, "b");
    const direct = N{ .kind = "CallExpr", .children = &.{ .{ .kind = "ImplicitCastExpr", .ty = "half", .children = &.{ ref("sqrt") } }, .{ .kind = "ImplicitCastExpr", .ty = "half", .children = &.{ar} } } };
    // Callee decay is resolved; the argument implicit cast is not stripped.
    try expect("(op.sqrt (op.H a))", try ctx.expr(direct));
    const inner = c.Context{
        .allocator = alloc,
        .source = src,
        .leaves = &.{.{ "a", "a" }, .{ "b", "b" }},
        .casts = &.{.{ "half", "H" }},
        .calls = &.{
            .{ .name = "sqrt", .arity = 1, .field = "sqrt" },
            .{ .name = "mix", .arity = 2, .field = "mix" },
            .{ .name = "bad", .arity = 1, .field = "" },
        },
        .unverified = &u,
    };
    const call = N{ .kind = "CallExpr", .children = &.{ ref("mix"), ar, br } };
    try expect("(op.mix a b)", try inner.expr(call));
    const sqrt_call = N{ .kind = "CallExpr", .children = &.{ ref("sqrt"), .{ .kind = "ImplicitCastExpr", .ty = "half", .children = &.{ar} } } };
    try expect("(op.sqrt (op.H a))", try inner.expr(sqrt_call));
    try rejects(error.UnverifiedNode, inner.expr(.{ .kind = "CallExpr", .children = &.{ ref("unknown"), ar } }));
    try rejects(error.UnverifiedNode, inner.expr(.{ .kind = "CallExpr", .children = &.{ ref("bad"), ar } }));
    try expect("CallExpr", u.kind);
    const empty_call = c.Context{
        .allocator = alloc,
        .source = src,
        .leaves = &.{.{ "a", "a" }, .{ "b", "b" }},
        .calls = &.{.{ .name = "bad", .arity = 1, .field = "" }},
    };
    try rejects(error.UnverifiedNode, empty_call.expr(.{ .kind = "CallExpr", .children = &.{ ref("bad"), ar } }));
    try rejects(error.UnverifiedNode, inner.expr(.{ .kind = "CallExpr", .children = &.{ ref("unknown"), ar } }));
    try rejects(error.Arity, inner.expr(.{ .kind = "CallExpr" }));
    try rejects(error.Arity, inner.expr(.{ .kind = "CallExpr", .children = &.{ref("sqrt")} }));
    try rejects(error.UnverifiedNode, inner.expr(.{ .kind = "CallExpr", .children = &.{ .{ .kind = "MemberExpr", .name = "f" }, ar } }));
    try rejects(error.UnverifiedNode, inner.expr(.{ .kind = "CallExpr", .children = &.{ ref("sqrt"), ar, br } }));
}

test "X16 typed operators classify float, signed, and unsigned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = "a b";
    const ar = sref(src, "a");
    const br = sref(src, "b");
    const ctx: c.Context = .{ .allocator = alloc, .source = src, .leaves = &.{ .{ "a", "a" }, .{ "b", "b" } } };
    const fdiv: N = .{ .kind = "BinaryOperator", .op = "/", .ty = "float", .children = &.{ ar, br } };
    try expect("(op.div a b)", try ctx.expr(fdiv));
    const udiv: N = .{ .kind = "BinaryOperator", .op = "/", .ty = "const unsigned int", .children = &.{ ar, br } };
    try expect("(op.div_u a b)", try ctx.expr(udiv));
    const sdiv: N = .{ .kind = "BinaryOperator", .op = "/", .ty = "device int", .children = &.{ ar, br } };
    try expect("(op.div_s a b)", try ctx.expr(sdiv));
    const missing: N = .{ .kind = "BinaryOperator", .op = "/", .children = &.{ ar, br } };
    try rejects(error.AmbiguousOperandType, ctx.expr(missing));
    var m_a = ar;
    m_a.ty = "uint";
    const mixed: N = .{ .kind = "BinaryOperator", .op = "/", .ty = "float", .children = &.{ m_a, br } };
    try rejects(error.MixedOperandTypes, ctx.expr(mixed));
    const smod: N = .{ .kind = "BinaryOperator", .op = "%", .ty = "int", .children = &.{ ar, br } };
    try expect("(op.mod_s a b)", try ctx.expr(smod));
    const umod: N = .{ .kind = "BinaryOperator", .op = "%", .ty = "size_t", .children = &.{ ar, br } };
    try expect("(op.mod_u a b)", try ctx.expr(umod));
    try rejects(error.AmbiguousOperandType, ctx.expr(.{ .kind = "BinaryOperator", .op = "%", .ty = "float", .children = &.{ ar, br } }));
    const fmod_mixed: N = .{ .kind = "BinaryOperator", .op = "%", .ty = "int", .children = &.{ m_a, br } };
    try rejects(error.MixedOperandTypes, ctx.expr(fmod_mixed));
    var s_a = ar;
    s_a.ty = "int";
    const shr: N = .{ .kind = "BinaryOperator", .op = ">>", .ty = "int", .children = &.{ s_a, br } };
    try expect("(op.shr_s a b)", try ctx.expr(shr));
    const ushr: N = .{ .kind = "BinaryOperator", .op = ">>", .ty = "uint", .children = &.{ m_a, br } };
    try expect("(op.shr_u a b)", try ctx.expr(ushr));
    try rejects(error.AmbiguousOperandType, ctx.expr(.{ .kind = "BinaryOperator", .op = ">>", .ty = "float", .children = &.{ ar, br } }));
    try rejects(error.AmbiguousOperandType, ctx.expr(.{ .kind = "BinaryOperator", .op = ">>", .children = &.{ ar, br } }));
    const cmps = [_][2]S{
        .{ "==", "eq" }, .{ "!=", "ne" }, .{ "<", "lt" }, .{ "<=", "le" },
        .{ ">", "gt" }, .{ ">=", "ge" }, .{ "&&", "and_" }, .{ "||", "or_" },
        .{ "&", "bitAnd" }, .{ "|", "bitOr" }, .{ "^", "bitXor" }, .{ "<<", "shl" },
    };
    for (cmps) |p| {
        const expected = try std.fmt.allocPrint(alloc, "(op.{s} a b)", .{p[1]});
        try expect(expected, try ctx.expr(.{ .kind = "BinaryOperator", .op = p[0], .children = &.{ ar, br } }));
    }
    const overloaded: N = .{ .kind = "CXXOperatorCallExpr", .ty = "uint", .children = &.{ ref("operator/"), ar, br } };
    try expect("(op.div_u a b)", try ctx.expr(overloaded));
    try expect("(op.add a b)", try ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "+=", .children = &.{ ar, br } }));
    try expect("(op.sub a b)", try ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "-=", .children = &.{ ar, br } }));
    try expect("(op.mul a b)", try ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "*=", .children = &.{ ar, br } }));
    try expect("(op.div a b)", try ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "/=", .ty = "float", .children = &.{ ar, br } }));
    try rejects(error.InvalidRule, ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "=", .children = &.{ ar, br } }));
    try rejects(error.Arity, ctx.expr(.{ .kind = "CompoundAssignOperator", .op = "+=" }));
    try rejects(error.UnsupportedOperator, ctx.expr(.{ .kind = "BinaryOperator", .op = "?", .children = &.{ ar, br } }));
    // A /= rule on a malformed node is an arity error; unmatched operators are skipped.
    var out = std.Io.Writer.Allocating.init(alloc);
    const bad_div = N{ .kind = "CompoundAssignOperator", .op = "/=", .children = &.{ar} };
    try rejects(error.Arity, ctx.terms(&out.writer, &bad_div, &.{c.rule("a", "/=", "d", "a b")}));
    var init_node = span(src, "a", .{ .kind = "VarDecl", .name = "v", .children = &.{ar} });
    var init_out = std.Io.Writer.Allocating.init(alloc);
    try ctx.terms(&init_out.writer, &init_node, &.{c.rule("v", "init", "copy", "a")});
    try expect("def copy (op : Arithmetic α) (a : α) := a\n", init_out.written());
    init_node.children = &.{};
    try rejects(error.Arity, ctx.terms(&out.writer, &init_node, &.{c.rule("v", "init", "copy", "a")}));
}

test "X16 compound rules keep lhs and classify division assignment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = "x-=y";
    const lhs: N = sref(src, "x");
    const rhs: N = sref(src, "y");
    const node: N = span(src, "x-=y", .{ .kind = "CompoundAssignOperator", .op = "-=", .children = &.{ lhs, rhs } });
    const ctx = c.Context{ .allocator = alloc, .source = src, .leaves = &.{ .{ "x", "x" }, .{ "y", "y" } } };
    var out = std.Io.Writer.Allocating.init(alloc);
    try ctx.terms(&out.writer, &node, &.{c.rule("x", "-=", "minus", "x y")});
    // On main -= dropped the lhs and emitted "y".
    try expect("def minus (op : Arithmetic α) (x y : α) := (op.sub x y)\n", out.written());
    const div_src = "x/=y";
    var dlhs: N = sref(div_src, "x");
    dlhs.ty = "float";
    var drhs: N = sref(div_src, "y");
    drhs.ty = "float";
    const dnode: N = span(div_src, "x/=y", .{ .kind = "CompoundAssignOperator", .op = "/=", .ty = "float", .children = &.{ dlhs, drhs } });
    const dctx = c.Context{ .allocator = alloc, .source = div_src, .leaves = &.{ .{ "x", "x" }, .{ "y", "y" } } };
    var dout = std.Io.Writer.Allocating.init(alloc);
    try dctx.terms(&dout.writer, &dnode, &.{c.rule("x", "/=", "divide", "x y")});
    try expect("def divide (op : Arithmetic α) (x y : α) := (op.div x y)\n", dout.written());
}

test "X14 X26 control flow and unmodeled nodes fail unverified" {
    try std.testing.expect(!@hasField(c.Rule, "requires_ref"));
    try std.testing.expect(!@hasField(c.Rule, "excludes_ref"));
    try std.testing.expect(!@hasField(c.Rule, "binary_only"));
    try rejects(error.UnknownField, std.json.parseFromSliceLeaky(c.Rule, std.testing.allocator,
        \\{"lhs":"a","op":"=","name":"n","args":"a","requires_ref":"w"}
    , .{}));
    try rejects(error.UnknownField, std.json.parseFromSliceLeaky(c.Rule, std.testing.allocator,
        \\{"lhs":"a","op":"=","name":"n","args":"a","excludes_ref":"w"}
    , .{}));
    try rejects(error.UnknownField, std.json.parseFromSliceLeaky(c.Rule, std.testing.allocator,
        \\{"lhs":"a","op":"=","name":"n","args":"a","binary_only":true}
    , .{}));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const kinds = [_]S{ "IfStmt", "ForStmt", "WhileStmt", "SwitchStmt", "CXXThrowExpr", "ReturnStmt", "DoStmt", "CXXForRangeStmt", "GotoStmt", "BreakStmt", "ContinueStmt" };
    for (kinds) |kind| {
        const src = "q\nif";
        var u: c.Unverified = .{};
        var consumed: c.Consumed = .empty;
        const node: N = .{ .kind = kind, .start = 2, .stop = 3 };
        try rejects(error.UnverifiedNode, c.audit(&consumed, &node, src, &u));
        try expect(kind, u.kind);
        try std.testing.expectEqual(@as(u32, 2), u.line);
    }
    // Containers: FunctionDecl skips ParmVarDecl, CompoundStmt/DeclStmt recurse, NullStmt is a no-op.
    var consumed: c.Consumed = .empty;
    const leaf_arr = try alloc.alloc(N, 1);
    leaf_arr[0] = a;
    try consumed.put(alloc, &leaf_arr[0], {});
    const body_items = try alloc.alloc(N, 2);
    body_items[0] = .{ .kind = "NullStmt" };
    body_items[1] = .{ .kind = "DeclStmt", .children = leaf_arr };
    const fn_items = try alloc.alloc(N, 2);
    fn_items[0] = .{ .kind = "ParmVarDecl", .name = "p" };
    fn_items[1] = .{ .kind = "CompoundStmt", .children = body_items };
    const fn_node: N = .{ .kind = "FunctionDecl", .name = "f", .children = fn_items };
    try c.audit(&consumed, &fn_node, "a", null);
    const method_items = try alloc.alloc(N, 1);
    method_items[0] = .{ .kind = "CompoundStmt", .children = body_items };
    const method_node: N = .{ .kind = "CXXMethodDecl", .name = "m", .children = method_items };
    try c.audit(&consumed, &method_node, "a", null);
    // A rule site consumes its subtree; an IfStmt sibling is unverified.
    const src = "x=a;\ny=0";
    const assign: N = span(src, "x=a", .{ .kind = "BinaryOperator", .op = "=", .children = &.{
        .{ .kind = "DeclRefExpr", .name = "x", .start = 0, .stop = 1 },
        .{ .kind = "DeclRefExpr", .name = "a", .start = 2, .stop = 3 },
    } });
    const if_node: N = .{ .kind = "IfStmt", .start = 5, .stop = 8, .children = &.{.{ .kind = "BinaryOperator", .op = "+" } } };
    const root_arr = try alloc.alloc(N, 2);
    root_arr[0] = assign;
    root_arr[1] = if_node;
    const root: N = .{ .kind = "CompoundStmt", .children = root_arr };
    var u: c.Unverified = .{};
    const ctx = c.Context{ .allocator = alloc, .source = src, .leaves = &.{ .{ "x", "x" }, .{ "a", "a" } }, .unverified = &u };
    var out = std.Io.Writer.Allocating.init(alloc);
    try rejects(error.UnverifiedNode, ctx.terms(&out.writer, &root, &.{c.rule("x", "=", "term", "x a")}));
    try expect("IfStmt", u.kind);
    try std.testing.expectEqual(@as(u32, 2), u.line);
    // A matching rule nested under an IfStmt is still rejected at the guard.
    const guarded_conf = c.Context{ .allocator = alloc, .source = src, .leaves = &.{ .{ "x", "x" }, .{ "a", "a" } }, .unverified = &u };
    var garr = try alloc.alloc(N, 1);
    garr[0] = assign;
    const guarded: N = .{ .kind = "CompoundStmt", .children = &.{.{ .kind = "IfStmt", .start = 0, .stop = 3, .children = garr }} };
    try rejects(error.UnverifiedNode, guarded_conf.terms(&out.writer, &guarded, &.{c.rule("x", "=", "term", "x a")}));
}

test "X18 distances reject control-flow guards around reductions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const reduction: N = .{ .kind = "CompoundAssignOperator", .op = "+=", .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("shuffle"), a, one } } } };
    const guarded: N = .{ .kind = "IfStmt", .start = 1, .stop = 2, .children = &.{reduction} };
    const src = "\nacc+=shuf(acc,8)";
    var u: c.Unverified = .{};
    var out = std.Io.Writer.Allocating.init(alloc);
    var count: usize = 0;
    const run: c.Reductions = .{
        .accumulator = "a",
        .callee = "shuffle",
        .out = &out.writer,
        .count = &count,
        .allocator = alloc,
        .source = src,
        .unverified = &u,
    };
    // On main distances recursed through IfStmt silently.
    try rejects(error.UnverifiedNode, run.collect(&guarded));
    try expect("IfStmt", u.kind);
    try std.testing.expectEqual(@as(u32, 2), u.line);
    var straight_counts: usize = 0;
    var straight_out = std.Io.Writer.Allocating.init(alloc);
    var consumed: c.Consumed = .empty;
    const straight: c.Reductions = .{
        .accumulator = "a",
        .callee = "shuffle",
        .out = &straight_out.writer,
        .count = &straight_counts,
        .allocator = alloc,
        .source = "",
        .consumed = &consumed,
    };
    try straight.collect(&reduction);
    try expect("1", straight_out.written());
    try std.testing.expect(consumed.contains(&reduction));
    const bad: N = .{ .kind = "CompoundAssignOperator", .op = "+=" };
    try rejects(error.Arity, straight.collect(&bad));
    try rejects(error.InvalidReduction, straight.collect(&.{
        .kind = "CompoundAssignOperator",
        .op = "+=",
        .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("other"), a, one } } },
    }));
    try rejects(error.InvalidReduction, straight.collect(&.{
        .kind = "CompoundAssignOperator",
        .op = "+=",
        .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("shuffle"), a } } },
    }));
}

test "normalized declarations, span validation, literals, reductions, and call collection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const root = try c.parse(alloc,
        \\{"kind":"VarDecl","name":"v","start":0,"stop":2,"children":[{"kind":"IntegerLiteral","value":"1"}]}
    , "v1");
    try expect("v1", try root.text("v1"));
    try rejects(error.InvalidSpan, root.text("v"));
    try rejects(error.MissingDeclaration, c.parse(alloc,
        \\{"kind":"VarDecl","stop":1}
    , "v"));
    var found: ?*const N = null;
    try root.findVarDecl("v", &found);
    try std.testing.expectEqual(@as(u32, 1), try found.?.children[0].int());
    try rejects(error.DuplicateBinding, root.findVarDecl("v", &found));
    try rejects(error.Arity, a.only());
    try rejects(error.ExpectedInteger, a.int());
    try rejects(error.InvalidBinary, a.sides("+"));
    var out = std.Io.Writer.Allocating.init(alloc);
    try root.emitNumbers(&out.writer, "values");
    var count: usize = 0;
    const reduction: N = .{ .kind = "CompoundAssignOperator", .op = "+=", .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("shuffle"), a, one } } } };
    const run: c.Reductions = .{ .accumulator = "a", .callee = "shuffle", .out = &out.writer, .count = &count, .allocator = alloc };
    try run.collect(&reduction);
    try run.collect(&reduction);
    try expect("def values : List Nat := [1]\n1, 1", out.written());
    try rejects(error.InvalidReduction, run.collect(&.{ .kind = "CompoundAssignOperator", .op = "+=", .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("other"), a, one } } } }));
    try rejects(error.Arity, run.collect(&.{ .kind = "CompoundAssignOperator", .op = "+=" }));

    const body: N = .{
        .kind = "CompoundStmt",
        .children = &.{
            .{ .kind = "CallExpr", .children = &.{ .{ .kind = "ImplicitCastExpr", .children = &.{ref("mlx_add")} }, a, b } },
            .{ .kind = "CXXMemberCallExpr", .children = &.{ .{ .kind = "MemberExpr", .name = "ndim" } } },
        },
    };
    var calls: std.ArrayList(S) = .empty;
    try body.collectCalls(alloc, &calls);
    try std.testing.expectEqual(@as(usize, 2), calls.items.len);
    try expect("mlx_add", calls.items[0]);
    try expect("ndim", calls.items[1]);
}

test "Boolean composition and C++ wrappers fail closed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const conj = bin("&&", &.{ a, .{ .kind = "UnaryOperator", .op = "!", .children = &.{b} } });
    try expect("((a && (!b)) || b)", try c.predicate(alloc, bin("||", &.{ conj, b }), atom));
    try rejects(error.UnknownAtom, c.predicate(alloc, one, atom));
    const wrapped_b: N = .{ .kind = "ExprWithCleanups", .children = &.{.{
        .kind = "MaterializeTemporaryExpr",
        .children = &.{b},
    }} };
    const ctx: c.Context = .{ .allocator = alloc, .source = "a" };
    // Temporary wrappers are no longer transparently stripped.
    try rejects(error.UnverifiedNode, ctx.expr(wrapped_b));
    const src = "a b c d e";
    const ar = sref(src, "a");
    const br = sref(src, "b");
    const cr = sref(src, "c");
    const dr = sref(src, "d");
    const er = sref(src, "e");
    const sum: N = .{ .kind = "ParenExpr", .children = &.{bin("+", &.{ ar, br })} };
    const diff: N = .{ .kind = "CXXOperatorCallExpr", .children = &.{ ref("operator-"), cr, dr } };
    const div: N = .{ .kind = "BinaryOperator", .op = "/", .ty = "float", .children = &.{ bin("*", &.{ sum, diff }), er } };
    const leaves_ctx: c.Context = .{ .allocator = alloc, .source = src, .leaves = &.{ .{ "a", "a" }, .{ "b", "b" }, .{ "c", "c" }, .{ "d", "d" }, .{ "e", "e" } } };
    try expect("(op.div (op.mul (op.add a b) (op.sub c d)) e)", try leaves_ctx.expr(div));
    try rejects(error.Arity, leaves_ctx.expr(bin("*", &.{a})));
    try rejects(error.AmbiguousOperandType, leaves_ctx.expr(bin("%", &.{ a, b })));
    try rejects(error.UnverifiedNode, leaves_ctx.expr(one));
    try rejects(error.UnverifiedNode, ctx.expr(.{ .kind = "CXXThrowExpr" }));
    try rejects(error.UnverifiedNode, ctx.expr(.{ .kind = "LambdaExpr" }));
    try rejects(error.UnverifiedNode, ctx.expr(.{ .kind = "CXXDynamicCastExpr", .ty = "float", .children = &.{a} }));
}
