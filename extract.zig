const std = @import("std");
const clanglean = @import("root.zig");
const Node = clanglean.Node;
const S = []const u8;

const Pair = struct { from: S, to: S };
const CastSpec = struct { ty: S, field: S = "" };
const RoundNearestEven = struct { var_name: S, input: S, name: S };
const DistanceSpec = struct { accumulator: S, callee: S, name: S };
const PredRule = struct { var_name: S, name: S, args: S, atoms: []const Pair };
const DeclSpec = struct {
    name: S,
    leaves: []const Pair = &.{},
    spellings: ?[]const Pair = null,
    casts: ?[]const CastSpec = null,
    calls: ?[]const clanglean.Call = null,
    rules: []const clanglean.Rule = &.{},
    predicates: []const PredRule = &.{},
    numbers: ?S = null,
    round_nearest_even: ?RoundNearestEven = null,
    distances: ?DistanceSpec = null,
};
const Spec = struct {
    lean_output: S = "Clang.lean",
    sites_output: ?S = null,
    spans_output: ?S = null,
    header: S = "",
    footer: S = "",
    spellings: []const Pair = &.{},
    casts: []const CastSpec = &.{},
    calls: []const clanglean.Call = &.{},
    declarations: []const DeclSpec,
};
const AbiDecl = struct {
    kind: S = "",
    name: S = "",
    qual_name: S = "",
    ty: S = "",
};

fn eq(x: S, y: S) bool {
    return std.mem.eql(u8, x, y);
}

var mem: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var sites: std.Io.Writer.Allocating = undefined;
var spans: std.Io.Writer.Allocating = undefined;
var unit: S = undefined;
var record_sites: bool = false;
var current_source: S = "";
var current_pred_atoms: []const Pair = &.{};

fn fmt(comptime f: S, args: anytype) S {
    return std.fmt.allocPrint(mem, f, args) catch @panic("allocation");
}
fn fail(comptime f: S, args: anytype) noreturn {
    std.debug.print(f ++ "\n", args);
    std.process.exit(1);
}
fn read(path: S) !S {
    return std.Io.Dir.cwd().readFileAlloc(io, path, mem, .limited(128 * 1024 * 1024));
}
fn save(path: S, bytes: S) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}
fn record(start: usize, stop: usize, name: S) void {
    sites.writer.print("{s}\t{d}\t{d}\t{s}\n", .{ std.fs.path.basename(unit), start, stop, name }) catch @panic("site output");
}
fn toPairs(items: []const Pair) ![][2]S {
    const out = try mem.alloc([2]S, items.len);
    for (items, 0..) |p, i| out[i] = .{ p.from, p.to };
    return out;
}
fn toCasts(items: []const CastSpec) ![][2]S {
    const out = try mem.alloc([2]S, items.len);
    for (items, 0..) |c, i| out[i] = .{ c.ty, c.field };
    return out;
}
fn predAtom(n: Node) !S {
    const raw = try clanglean.compactSource(mem, current_source, n);
    for (current_pred_atoms) |p| if (eq(raw, p.from)) return p.to;
    return error.UnknownPredicateAtom;
}
fn lowerRound(out: *std.Io.Writer, n: *const Node, r: RoundNearestEven, consumed: *clanglean.Consumed) !void {
    var rounded: ?*const Node = null;
    try n.findVarDecl(r.var_name, &rounded);
    const decl = rounded orelse return error.MissingRounding;
    const rounding = try (try decl.only()).strip();
    if (record_sites) record(rounding.start, rounding.stop, r.name);
    const shift = try rounding.sides(">>");
    const plus = try shift[0].sides("+");
    const bias = try plus[0].sides("+");
    const mask = try plus[1].sides("&");
    const retained = try mask[0].sides(">>");
    const bits = try shift[1].int();
    if (bits >= 32 or !eq((try bias[0].strip()).name, r.input) or !eq((try retained[0].strip()).name, r.input) or bits != try retained[1].int() or try mask[1].int() != 1) return error.InvalidRounding;
    const divisor = @as(u32, 1) << @intCast(bits);
    try out.print("def {s} (x : Nat) := (x + {d} + x / {d} % 2) / {d}\n", .{ r.name, try bias[1].int(), divisor, divisor });
    try consumed.put(mem, decl, {});
}

fn checkDerived(decl: DeclSpec) !void {
    if (decl.casts) |casts| for (casts) |c| if (c.field.len == 0) return error.EmptyCastField;
    if (decl.calls) |calls| for (calls) |p| if (p.field.len == 0) return error.EmptyCallField;
}

fn reportError(name: S, err: anyerror, u: clanglean.Unverified) noreturn {
    if (err == error.UnverifiedNode) fail("{s}: unverified({s}, {d})", .{ name, u.kind, u.line });
    fail("{s}: {s}", .{ name, @errorName(err) });
}

fn lowerDecl(out: *std.Io.Writer, source: S, spec: Spec, decl: DeclSpec, n: *const Node) !void {
    try checkDerived(decl);
    const has_lowering = decl.round_nearest_even != null or decl.numbers != null or
        decl.predicates.len != 0 or decl.rules.len != 0 or decl.distances != null;
    if (!has_lowering) return error.SpanOnlyDeclaration;
    if (spec.spans_output != null) try spans.writer.writeAll(try n.text(source));
    var consumed: clanglean.Consumed = .empty;
    var u: clanglean.Unverified = .{};
    if (decl.round_nearest_even) |r| {
        lowerRound(out, n, r, &consumed) catch |err| reportError(n.name, err, u);
    }
    if (decl.numbers) |name| {
        const list = n.only() catch |err| fail("{s}: {s}", .{ n.name, @errorName(err) });
        if (record_sites) record(list.start, list.stop, name);
        list.emitNumbers(out, name) catch |err| reportError(n.name, err, u);
        try consumed.put(mem, n, {});
    }
    if (decl.predicates.len != 0) {
        current_source = source;
        for (decl.predicates) |pr| {
            var found: ?*const Node = null;
            n.findVarDecl(pr.var_name, &found) catch |err| reportError(n.name, err, u);
            const decl_node = found orelse fail("{s}: MissingPredicate", .{n.name});
            const cond = (decl_node.only() catch |err| reportError(n.name, err, u)).strip() catch |err| reportError(n.name, err, u);
            current_pred_atoms = pr.atoms;
            const term = clanglean.predicate(mem, cond, predAtom) catch |err| reportError(n.name, err, u);
            if (record_sites) record(cond.start, cond.stop, pr.name);
            try out.print("def {s} ({s} : Bool) : Bool := {s}\n", .{ pr.name, pr.args, term });
            try consumed.put(mem, decl_node, {});
        }
    }
    if (decl.rules.len != 0) {
        const leaves = try toPairs(decl.leaves);
        const spellings = try toPairs(decl.spellings orelse spec.spellings);
        const casts = try toCasts(decl.casts orelse spec.casts);
        const ctx: clanglean.Context = .{
            .allocator = mem,
            .source = source,
            .leaves = leaves,
            .spellings = spellings,
            .casts = casts,
            .calls = decl.calls orelse spec.calls,
            .record = if (record_sites) record else null,
            .consumed = &consumed,
            .unverified = &u,
        };
        ctx.terms(out, n, decl.rules) catch |err| reportError(n.name, err, u);
    }
    if (decl.distances) |d| {
        try out.print("def {s} : List Nat := [", .{d.name});
        var count: usize = 0;
        var run: clanglean.Reductions = .{
            .accumulator = d.accumulator,
            .callee = d.callee,
            .out = out,
            .count = &count,
            .allocator = mem,
            .source = source,
            .consumed = &consumed,
            .unverified = &u,
        };
        run.collect(n) catch |err| reportError(n.name, err, u);
        try out.writeAll("]\n");
    }
    clanglean.audit(&consumed, n, source, &u) catch |err| reportError(n.name, err, u);
}

fn emitAbiTsv(in_path: S, out_path: S) !void {
    var sigs: std.StringHashMapUnmanaged(S) = .empty;
    var names: std.ArrayList(S) = .empty;
    var rows = std.mem.tokenizeScalar(u8, try read(in_path), 10);
    while (rows.next()) |row| {
        const d = try std.json.parseFromSliceLeaky(AbiDecl, mem, row, .{ .ignore_unknown_fields = true });
        if (!eq(d.kind, "FunctionDecl") or d.name.len == 0 or d.ty.len == 0) continue;
        const entry = try sigs.getOrPut(mem, d.name);
        if (entry.found_existing) {
            if (!eq(entry.value_ptr.*, d.ty)) fail("conflicting signature for {s}", .{d.name});
        } else {
            entry.value_ptr.* = d.ty;
            try names.append(mem, d.name);
        }
    }
    std.mem.sort(S, names.items, {}, struct {
        fn less(_: void, a: S, b: S) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    var out = std.Io.Writer.Allocating.init(mem);
    for (names.items) |name| try out.writer.print("{s}\t{s}\n", .{ name, sigs.get(name).? });
    try save(out_path, out.written());
}

pub fn main(init: std.process.Init) !void {
    mem = init.arena.allocator();
    io = init.io;
    const args = try init.minimal.args.toSlice(mem);
    if (args.len == 4 and eq(args[1], "--abi")) return emitAbiTsv(args[2], args[3]);
    if (args.len < 5 or (args.len - 3) % 2 != 0) return error.ExpectedSpecOutputAndSourcePairs;
    const spec = try std.json.parseFromSliceLeaky(Spec, mem, try read(args[1]), .{});
    for (spec.casts) |c| if (c.field.len == 0) fail("EmptyCastField", .{});
    for (spec.calls) |p| if (p.field.len == 0) fail("EmptyCallField", .{});
    for (spec.declarations) |decl| checkDerived(decl) catch |err| fail("{s}: {s}", .{ decl.name, @errorName(err) });
    const out_dir = args[2];
    record_sites = spec.sites_output != null;
    spans = std.Io.Writer.Allocating.init(mem);
    sites = std.Io.Writer.Allocating.init(mem);
    var decl_map: std.StringHashMapUnmanaged(DeclSpec) = .empty;
    for (spec.declarations) |decl| {
        const entry = try decl_map.getOrPut(mem, decl.name);
        if (entry.found_existing) return error.DuplicateDeclarationSpec;
        entry.value_ptr.* = decl;
    }
    var lean = std.Io.Writer.Allocating.init(mem);
    try lean.writer.writeAll(spec.header);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var i: usize = 3;
    while (i < args.len) : (i += 2) {
        unit = args[i];
        const source = try read(unit);
        var rows = std.mem.tokenizeScalar(u8, try read(args[i + 1]), 10);
        while (rows.next()) |row| {
            const root = try clanglean.parse(mem, row, source);
            const decl = decl_map.get(root.name) orelse fail("unknown declaration {s}", .{root.name});
            if ((try seen.getOrPut(mem, root.name)).found_existing) fail("ambiguous declaration {s}", .{root.name});
            lowerDecl(&lean.writer, source, spec, decl, &root) catch |err| fail("{s}: {s}", .{ root.name, @errorName(err) });
        }
    }
    if (seen.count() != spec.declarations.len) fail("expected {d} declarations, got {d}", .{ spec.declarations.len, seen.count() });
    try lean.writer.writeAll(spec.footer);
    try save(fmt("{s}/{s}", .{ out_dir, spec.lean_output }), lean.written());
    if (spec.sites_output) |name| try save(fmt("{s}/{s}", .{ out_dir, name }), sites.written());
    if (spec.spans_output) |name| try save(fmt("{s}/{s}", .{ out_dir, name }), spans.written());
}
