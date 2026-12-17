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
fn atom(n: N) !S {
    if (!n.is("DeclRefExpr")) return error.UnknownAtom;
    return n.name;
}
const a = ref("a");
const b = ref("b");
const one: N = .{ .kind = "IntegerLiteral", .value = "1" };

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
    var found: ?N = null;
    try root.findInit("v", &found);
    try std.testing.expectEqual(@as(u32, 1), try found.?.int());
    try rejects(error.DuplicateBinding, root.findInit("v", &found));
    try rejects(error.Arity, a.only());
    try rejects(error.ExpectedInteger, a.int());
    try rejects(error.InvalidBinary, a.sides("+"));
    var out = std.Io.Writer.Allocating.init(alloc);
    try root.emitNumbers(&out.writer, "values");
    var count: usize = 0;
    const reduction: N = .{ .kind = "CompoundAssignOperator", .op = "+=", .children = &.{ a, .{ .kind = "CallExpr", .children = &.{ ref("shuffle"), a, one } } } };
    try reduction.distances("a", "shuffle", &out.writer, &count);
    try reduction.distances("a", "shuffle", &out.writer, &count);
    try expect("def values : List Nat := [1]\n1, 1", out.written());
    try rejects(error.InvalidReduction, reduction.distances("a", "other", &out.writer, &count));
    const bad: N = .{ .kind = "CompoundAssignOperator", .op = "+=" };
    try rejects(error.Arity, bad.distances("a", "shuffle", &out.writer, &count));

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

test "Boolean composition, C++ temporary wrappers, and grouped arithmetic" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const ctx: c.Context = .{ .allocator = alloc, .source = "a" };
    const wrapped_b: N = .{
        .kind = "ExprWithCleanups",
        .children = &.{.{
            .kind = "MaterializeTemporaryExpr",
            .children = &.{.{
                .kind = "CXXBindTemporaryExpr",
                .children = &.{.{ .kind = "ConstantExpr", .children = &.{b} }},
            }},
        }},
    };
    const conj = bin("&&", &.{ a, .{ .kind = "UnaryOperator", .op = "!", .children = &.{wrapped_b} } });
    try expect("((a && (!b)) || b)", try c.predicate(alloc, bin("||", &.{ conj, b }), atom));
    try rejects(error.UnknownAtom, c.predicate(alloc, one, atom));
    const sum: N = .{ .kind = "ParenExpr", .children = &.{bin("+", &.{ a, b })} };
    const diff: N = .{ .kind = "CXXOperatorCallExpr", .children = &.{ ref("operator-"), ref("c"), ref("d") } };
    try expect("(op.div (op.mul (op.add a b) (op.sub c d)) e)", try ctx.expr(bin("/", &.{ bin("*", &.{ sum, diff }), ref("e") })));
    try rejects(error.Arity, ctx.expr(bin("*", &.{a})));
    try rejects(error.UnsupportedOperator, ctx.expr(bin("%", &.{ a, b })));
    try rejects(error.UnsupportedNode, ctx.expr(one));
    // Fail-closed on unmodeled C++ constructs.
    try rejects(error.UnsupportedNode, ctx.expr(.{ .kind = "CXXThrowExpr" }));
    try rejects(error.UnsupportedNode, ctx.expr(.{ .kind = "LambdaExpr" }));
    try rejects(error.UnsupportedNode, ctx.expr(.{ .kind = "CXXDynamicCastExpr", .ty = "float", .children = &.{a} }));
}

var recorded: usize = 0;
fn record(start: usize, stop: usize, _: S) void {
    recorded += stop - start;
}

test "C/C++ casts, member call spellings, assignment filters, and conflicts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const ctx: c.Context = .{
        .allocator = alloc,
        .source = "v [i]x.ndim()",
        .record = record,
        .casts = &.{ .{ "float", "" }, .{ "Half", "T" } },
        .calls = &.{.{ .name = "sqrt", .arity = 1, .field = "sqrt" }},
        .spellings = &.{ .{ "v[i]", "val" }, .{ "x.ndim()", "rank" } },
    };
    const lhs: N = .{ .kind = "ArraySubscriptExpr", .stop = 5, .children = &.{ ref("v"), ref("i") } };
    const cast: N = .{ .kind = "CXXFunctionalCastExpr", .ty = "Half", .children = &.{a} };
    try expect("(op.T a)", try ctx.expr(.{ .kind = "CStyleCastExpr", .ty = "Half", .children = &.{a} }));
    try expect("(op.T a)", try ctx.expr(.{ .kind = "CXXStaticCastExpr", .ty = "Half", .children = &.{a} }));
    try expect("(op.T a)", try ctx.expr(.{ .kind = "CXXReinterpretCastExpr", .ty = "Half", .children = &.{a} }));
    try expect("(op.T a)", try ctx.expr(.{ .kind = "CXXConstCastExpr", .ty = "Half", .children = &.{a} }));
    try rejects(error.UnsupportedCast, ctx.expr(.{ .kind = "CStyleCastExpr", .ty = "int", .children = &.{a} }));
    const call: N = .{ .kind = "CallExpr", .children = &.{ ref("sqrt"), cast } };
    try expect("(op.sqrt (op.T a))", try ctx.expr(.{ .kind = "CXXUnresolvedConstructExpr", .ty = "float", .children = &.{call} }));
    try expect("val", try ctx.expr(.{ .kind = "MemberExpr", .stop = 5 }));
    try expect("rank", try ctx.expr(.{ .kind = "CXXMemberCallExpr", .start = 5, .stop = 13 }));
    try expect("val", try ctx.expr(.{ .kind = "MetalAsTypeCastExpr", .stop = 5 }));
    try rejects(error.Arity, ctx.expr(.{ .kind = "CallExpr" }));
    try rejects(error.UnsupportedCall, ctx.expr(.{ .kind = "CallExpr", .children = &.{ a, b } }));
    try rejects(error.UnsupportedCast, ctx.expr(.{ .kind = "CXXFunctionalCastExpr", .ty = "int" }));
    try rejects(error.Arity, ctx.expr(.{ .kind = "ArraySubscriptExpr" }));
    try rejects(error.InvalidBase, ctx.expr(.{ .kind = "ArraySubscriptExpr", .children = &.{ one, a } }));
    const plain = bin("=", &.{ lhs, a });
    const weighted = bin("=", &.{ lhs, bin("*", &.{ ref("weight"), cast }) });
    const root: N = .{ .kind = "CompoundStmt", .children = &.{ plain, weighted, bin("+=", &.{ lhs, b }), .{ .kind = "VarDecl", .name = "t", .children = &.{b} } } };
    var yes = c.rule("v[i]", "=", "weighted", "weight a");
    yes.requires_ref = "weight";
    var no = c.rule("v[i]", "=", "plain", "a");
    no.excludes_ref = "weight";
    var out = std.Io.Writer.Allocating.init(alloc);
    recorded = 0;
    try ctx.terms(&out.writer, root, &.{ yes, no, c.rule("v[i]", "+=", "sum", "v b"), c.rule("t", "init", "copy", "b") });
    try std.testing.expectEqual(@as(usize, 4), recorded);
    try expect(
        \\def weighted (op : Arithmetic α) (weight a : α) := (op.mul weight (op.T a))
        \\def plain (op : Arithmetic α) (a : α) := a
        \\def sum (op : Arithmetic α) (v b : α) := (op.add v b)
        \\def copy (op : Arithmetic α) (b : α) := b
        \\
    , out.written());
    yes.requires_ref = null;
    try rejects(error.InconsistentSites, ctx.terms(&out.writer, root, &.{yes}));
    yes.binary_only = true;
    try ctx.terms(&out.writer, root, &.{yes});
    yes.count = 2;
    try rejects(error.SiteCount, ctx.terms(&out.writer, root, &.{yes}));
    yes.count = 0;
    try rejects(error.InvalidRule, ctx.terms(&out.writer, root, &.{yes}));
    try rejects(error.Arity, ctx.terms(&out.writer, bin("=", &.{a}), &.{no}));
}

test "strict leaves distinguish indices, names, and empty tables" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx: c.Context = .{ .allocator = arena.allocator(), .source = "v [i]v[j]ab", .leaves = &.{ .{ "v[i]", "x" }, .{ "a", "weight" } } };
    const x: N = .{ .kind = "ArraySubscriptExpr", .stop = 5, .children = &.{ ref("v"), ref("i") } };
    const y: N = .{ .kind = "ArraySubscriptExpr", .start = 5, .stop = 9, .children = &.{ ref("v"), ref("j") } };
    const weight: N = .{ .kind = "DeclRefExpr", .name = "a", .start = 9, .stop = 10 };
    const other: N = .{ .kind = "DeclRefExpr", .name = "b", .start = 10, .stop = 11 };
    try expect("(op.mul weight x)", try ctx.expr(bin("*", &.{ weight, x })));
    try rejects(error.UnknownLeaf, ctx.expr(y));
    try rejects(error.UnknownLeaf, ctx.expr(other));
    ctx.leaves = &.{};
    try rejects(error.UnknownLeaf, ctx.expr(x));
    ctx.leaves = &.{ .{ "a", "w" }, .{ "a", "a" } };
    try rejects(error.DuplicateLeaf, ctx.expr(weight));
}
