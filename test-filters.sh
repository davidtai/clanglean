#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

# 1. Unit tests for jq filters on synthetic Clang JSON fixtures.
fixture='{"inner":[
  {"kind":"FunctionDecl","loc":{"offset":2,"includedFrom":{"file":"other"}},"range":{"begin":{"offset":2},"end":{"offset":4,"tokLen":1}}},
  {"kind":"FunctionDecl","name":"demo_fn","loc":{"offset":6},"range":{"begin":{"offset":6},"end":{"offset":18,"tokLen":1}},"inner":[
    {"kind":"BinaryOperator","type":{"qualType":"float"},"opcode":"-","range":{"begin":{"offset":10},"end":{"offset":14,"tokLen":1}}},
    {"kind":"ImplicitCastExpr","isImplicit":true,"range":{"begin":{"offset":10},"end":{"offset":10,"tokLen":1}}}
  ]}
]}'
actual=$(jq -r --arg file input.c --argjson base 6 -f inventory.jq <<<"$fixture")
[[ $actual == $'input.c\t0\t13\tFunctionDecl\t\ninput.c\t4\t9\tBinaryOperator\t-\ninput.c\t4\t5\tImplicitCastExpr\t' ]]
jq -e -L . 'include "normalize"; .inner[1] | node | .children[0] |
    .start == 10 and .stop == 15 and .op == "-" and .ty == "float" and .children == []' <<<"$fixture"

cpp_tree='{"kind":"TranslationUnitDecl","inner":[
  {"kind":"NamespaceDecl","name":"core","inner":[
    {"kind":"CXXRecordDecl","name":"Norm","inner":[
      {"kind":"CXXMethodDecl","name":"eval_gpu","range":{"begin":{"offset":0},"end":{"offset":10,"tokLen":1}},"inner":[]}
    ]},
    {"kind":"FunctionTemplateDecl","name":"scale","range":{"begin":{"offset":12},"end":{"offset":30,"tokLen":1}},"inner":[
      {"kind":"FunctionDecl","name":"scale","range":{"begin":{"offset":12},"end":{"offset":20,"tokLen":1}},"inner":[]},
      {"kind":"FunctionDecl","name":"scale","range":{"begin":{"offset":21},"end":{"offset":30,"tokLen":1}},"inner":[{"kind":"TemplateArgument"}]}
    ]}
  ]}
]}'
selected=$(jq -c -L . --argjson names '["core::Norm::eval_gpu","core::scale"]' --argjson templates_only false -f select.jq <<<"$cpp_tree")
[[ $(printf '%s\n' "$selected" | jq -s 'map(.name) == ["core::Norm::eval_gpu","core::scale"] and .[1].stop == 21') == true ]]
tpl_only=$(jq -c -L . --argjson names '["core::Norm::eval_gpu","core::scale"]' --argjson templates_only true -f select.jq <<<"$cpp_tree")
[[ $(printf '%s\n' "$tpl_only" | jq -s 'map(.name) == ["core::scale"]') == true ]]

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 2. Mutator positive & negative tests.
printf 'float y = a * b;\n' > "$tmp/in.c"
bash mutate.sh "$tmp/in.c" 'a * b' 'b * a' "$tmp/out.c"
[[ $(cat "$tmp/out.c") == 'float y = b * a;' ]]
if bash mutate.sh "$tmp/in.c" 'absent' 'other' "$tmp/out.c" 2>/dev/null; then exit 1; fi

# 3. CLI flag validation tests.
if bash dump.sh --base -1 "$tmp/in.c" 2>/dev/null; then exit 1; fi
if bash dump.sh --lang invalid "$tmp/in.c" 2>/dev/null; then exit 1; fi
if bash dump.sh --templates-only "$tmp/in.c" 2>/dev/null; then exit 1; fi
if bash dump.sh --abi-decls --calls "$tmp/in.c" 2>/dev/null; then exit 1; fi

# 4. Real Clang C11 smoke test (ABI declarations, --abi TSV, macro-expanded call sites).
cat > "$tmp/api.h" <<'C'
typedef struct demo_arr_ { void *ctx; } demo_arr;
typedef enum demo_dt_ { DEMO_F32 = 0, DEMO_BF16 = 1 } demo_dt;
demo_arr demo_new_managed(void *data, const int *shape, int ndim, demo_dt dt, void *payload, void (*dtor)(void *));
int demo_add(demo_arr *res, const demo_arr a, const demo_arr b);
C
cat > "$tmp/smoke.c" <<'C'
#include "api.h"
#define CALL_ADD(r, x, y) demo_add(r, x, y)
int test_smoke(void) {
    demo_arr a = demo_new_managed(0, 0, 1, DEMO_F32, 0, 0);
    demo_arr r;
    return CALL_ADD(&r, a, a);
}
C
bash dump.sh --lang c -I "$tmp" --abi-decls --prefix demo_ "$tmp/smoke.c" > "$tmp/abi.jsonl"
jq -s -e '
  (map(select(.kind=="FunctionDecl" and .name=="demo_new_managed"))[0] |
    (.ty | contains("const int *")) and (.ty | contains("void (*)(void *)")) and (.params | length) == 6) and
  (map(select(.kind=="RecordDecl" and .name=="demo_arr_"))[0].fields | length == 1) and
  (map(select(.kind=="EnumDecl" and .name=="demo_dt_"))[0].constants == ["DEMO_F32","DEMO_BF16"]) and
  (map(select(.kind=="TypedefDecl" and .name=="demo_arr")) | length == 1)
' "$tmp/abi.jsonl" >/dev/null
zig run extract.zig -- --abi "$tmp/abi.jsonl" "$tmp/abi.tsv"
grep -Fq $'demo_add\tint (demo_arr *, const demo_arr, const demo_arr)' "$tmp/abi.tsv"
grep -Fq $'demo_new_managed\tdemo_arr (void *, const int *, int, demo_dt, void *, void (*)(void *))' "$tmp/abi.tsv"

bash dump.sh --lang c -I "$tmp" --calls --call-prefix demo_ "$tmp/smoke.c" > "$tmp/calls.jsonl"
jq -s -e 'length == 1 and .[0].fn == "test_smoke" and .[0].calls == ["demo_add","demo_new_managed"] and .[0].unresolved == []' "$tmp/calls.jsonl" >/dev/null

# Function pointer reference/call and top-level initializer call accounting.
cat > "$tmp/fp_ops.c" <<'C'
int demo_top(int x) { return x; }
int demo_add(int a, int b) { return a + b; }
int (*fp)(int) = demo_top;
int test_fp(int x) {
    int a = fp(x);
    int b = demo_add(a, x);
    return b;
}
C
bash dump.sh --lang c --calls --call-prefix demo_ "$tmp/fp_ops.c" > "$tmp/fp_calls.jsonl"
jq -s -e '
  length == 2 and
  (map(select(.fn == "<init>:fp"))[0] | .calls == ["demo_top"] and .unresolved == []) and
  (map(select(.fn == "test_fp"))[0] |
    .calls == ["demo_add"] and .unresolved == [{"kind":"indirect_call","line":5}])
' "$tmp/fp_calls.jsonl" >/dev/null
cat > "$tmp/init_ops.cpp" <<'CPP'
int demo_top(int x) { return x; }
int g = demo_top(3);
int test_init(int x) { return demo_top(x); }
CPP
bash dump.sh --lang cpp --calls --call-prefix demo_ "$tmp/init_ops.cpp" > "$tmp/init_calls.jsonl"
jq -s -e '
  length == 2 and
  (map(select(.fn == "<init>:g"))[0] | .calls == ["demo_top"] and .unresolved == []) and
  (map(select(.fn == "test_init"))[0] | .calls == ["demo_top"] and .unresolved == [])
' "$tmp/init_calls.jsonl" >/dev/null
cat > "$tmp/field_ops.cpp" <<'CPP'
struct Ops { int (*fn)(int); };
int demo_top(int x) { return x; }
int demo_use(Ops* o, int x) { int a = o->fn(x); int b = demo_top(x); return a + b; }
CPP
bash dump.sh --lang cpp --calls --call-prefix demo_ "$tmp/field_ops.cpp" > "$tmp/field_calls.jsonl"
jq -s -e '
  length == 1 and
  (.[0].fn == "demo_use" and .[0].calls == ["demo_top"] and
    .[0].unresolved == [{"kind":"indirect_call","line":3}])
' "$tmp/field_calls.jsonl" >/dev/null

# 4b. Whole-unit accounting and fail-closed spec validation through extract.zig.
printf 'x=a;if(0){}' > "$tmp/unit.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":11,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":3,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"DeclRefExpr","name":"a","ty":"int","start":2,"stop":3}]},{"kind":"IfStmt","start":4,"stop":11,"children":[]}]}' > "$tmp/unit.jsonl"
cat > "$tmp/unit_spec.json" <<'J'
{"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"a","to":"a"}],
  "rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}
J
if zig run extract.zig -- "$tmp/unit_spec.json" "$tmp" "$tmp/unit.c" "$tmp/unit.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'unverified(IfStmt, 1)' "$tmp/err"
printf 'x=a' > "$tmp/cast.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":3,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":3,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"ImplicitCastExpr","ty":"double","start":2,"stop":3,"children":[{"kind":"DeclRefExpr","name":"a","ty":"int","start":2,"stop":3}]}]}]}' > "$tmp/cast.jsonl"
cat > "$tmp/cast_spec.json" <<'J'
{"casts":[{"ty":"double","field":"D"}],
 "declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"a","to":"a"}],
  "rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}
J
zig run extract.zig -- "$tmp/cast_spec.json" "$tmp" "$tmp/cast.c" "$tmp/cast.jsonl"
grep -Fq '(op.D a)' "$tmp/Clang.lean"
cat > "$tmp/nocast_spec.json" <<'J'
{"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"a","to":"a"}],
  "rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}
J
if zig run extract.zig -- "$tmp/nocast_spec.json" "$tmp" "$tmp/cast.c" "$tmp/cast.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'f: unverified(ImplicitCastExpr, 1)' "$tmp/err"
cat > "$tmp/empty_cast_spec.json" <<'J'
{"casts":[{"ty":"double","field":""}],"declarations":[{"name":"f"}]}
J
if zig run extract.zig -- "$tmp/empty_cast_spec.json" "$tmp" "$tmp/cast.c" "$tmp/cast.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'EmptyCastField' "$tmp/err"
cat > "$tmp/empty_call_spec.json" <<'J'
{"calls":[{"name":"q","arity":1,"field":""}],"declarations":[{"name":"f"}]}
J
if zig run extract.zig -- "$tmp/empty_call_spec.json" "$tmp" "$tmp/cast.c" "$tmp/cast.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'EmptyCallField' "$tmp/err"
printf 'void g(){}' > "$tmp/span.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"g","start":0,"stop":9,"children":[]}' > "$tmp/span.jsonl"
printf '%s\n' '{"declarations":[{"name":"g"}]}' > "$tmp/span_spec.json"
if zig run extract.zig -- "$tmp/span_spec.json" "$tmp" "$tmp/span.c" "$tmp/span.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'g: SpanOnlyDeclaration' "$tmp/err"
printf '%s\n' '{"declarations":[{"name":"f","rules":[{"lhs":"x","op":"=","name":"term","args":"x a","requires_ref":"w"}]}]}' > "$tmp/filter_spec.json"
if zig run extract.zig -- "$tmp/filter_spec.json" "$tmp" "$tmp/cast.c" "$tmp/cast.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'UnknownField' "$tmp/err"

# X12: leaves:null is rejected; unmatched array subscript indices fail unverified.
printf 'x=k[qi+j+1]' > "$tmp/leaf.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":11,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":11,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"ArraySubscriptExpr","ty":"int","start":2,"stop":11,"children":[{"kind":"DeclRefExpr","name":"k","start":2,"stop":3},{"kind":"DeclRefExpr","name":"qi","start":4,"stop":6}]}]}]}' > "$tmp/leaf.jsonl"
printf '%s\n' '{"declarations":[{"name":"f","leaves":null,"rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}' > "$tmp/leaf_null_spec.json"
if zig run extract.zig -- "$tmp/leaf_null_spec.json" "$tmp" "$tmp/leaf.c" "$tmp/leaf.jsonl" 2>"$tmp/err"; then exit 1; fi
printf '%s\n' '{"declarations":[{"name":"f","rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}' > "$tmp/leaf_spec.json"
if zig run extract.zig -- "$tmp/leaf_spec.json" "$tmp" "$tmp/leaf.c" "$tmp/leaf.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'f: unverified(ArraySubscriptExpr, 1)' "$tmp/err"

# X13: all call arguments are preserved; empty call fields are rejected.
printf 'x=mix(a,b)' > "$tmp/call.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":10,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":10,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"CallExpr","ty":"int","start":2,"stop":10,"children":[{"kind":"DeclRefExpr","name":"mix","start":2,"stop":5},{"kind":"DeclRefExpr","name":"a","start":6,"stop":7},{"kind":"DeclRefExpr","name":"b","start":8,"stop":9}]}]}]}' > "$tmp/call.jsonl"
printf '%s\n' '{"calls":[{"name":"mix","arity":2,"field":"mix"}],"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"a","to":"a"},{"from":"b","to":"b"}],"rules":[{"lhs":"x","op":"=","name":"mixTerm","args":"a b"}]}]}' > "$tmp/call_spec.json"
zig run extract.zig -- "$tmp/call_spec.json" "$tmp" "$tmp/call.c" "$tmp/call.jsonl"
grep -Fq 'def mixTerm (op : Arithmetic α) (a b : α) := (op.mix a b)' "$tmp/Clang.lean"
printf '%s\n' '{"calls":[{"name":"mix","arity":2,"field":""}],"declarations":[{"name":"f"}]}' > "$tmp/call_empty_spec.json"
if zig run extract.zig -- "$tmp/call_empty_spec.json" "$tmp" "$tmp/call.c" "$tmp/call.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'EmptyCallField' "$tmp/err"

# X16: typed division and compound assignment keep both operands.
printf 'x=y/z' > "$tmp/div.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":5,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":5,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"BinaryOperator","op":"/","ty":"uint","start":2,"stop":5,"children":[{"kind":"DeclRefExpr","name":"y","ty":"uint","start":2,"stop":3},{"kind":"DeclRefExpr","name":"z","ty":"uint","start":4,"stop":5}]}]}]}' > "$tmp/div.jsonl"
printf '%s\n' '{"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"y","to":"y"},{"from":"z","to":"z"}],"rules":[{"lhs":"x","op":"=","name":"divTerm","args":"y z"}]}]}' > "$tmp/div_spec.json"
zig run extract.zig -- "$tmp/div_spec.json" "$tmp" "$tmp/div.c" "$tmp/div.jsonl"
grep -Fq 'def divTerm (op : Arithmetic α) (y z : α) := (op.div_u y z)' "$tmp/Clang.lean"
printf 'x-=y' > "$tmp/minus.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":4,"children":[{"kind":"CompoundAssignOperator","op":"-=","ty":"int","start":0,"stop":4,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"DeclRefExpr","name":"y","ty":"int","start":3,"stop":4}]}]}' > "$tmp/minus.jsonl"
printf '%s\n' '{"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"y","to":"y"}],"rules":[{"lhs":"x","op":"-=","name":"minusTerm","args":"x y"}]}]}' > "$tmp/minus_spec.json"
zig run extract.zig -- "$tmp/minus_spec.json" "$tmp" "$tmp/minus.c" "$tmp/minus.jsonl"
grep -Fq 'def minusTerm (op : Arithmetic α) (x y : α) := (op.sub x y)' "$tmp/Clang.lean"

# X18: distances under a control-flow guard fail unverified.
printf 'acc+=shuf(acc,8)' > "$tmp/dist.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":16,"children":[{"kind":"IfStmt","start":0,"stop":16,"children":[{"kind":"CompoundAssignOperator","op":"+=","ty":"float","start":0,"stop":16,"children":[{"kind":"DeclRefExpr","name":"acc","ty":"float","start":0,"stop":3},{"kind":"CallExpr","ty":"float","start":5,"stop":16,"children":[{"kind":"DeclRefExpr","name":"shuf","start":5,"stop":9},{"kind":"DeclRefExpr","name":"acc","ty":"float","start":10,"stop":13},{"kind":"IntegerLiteral","value":"8","start":14,"stop":15}]}]}]}]}' > "$tmp/dist.jsonl"
printf '%s\n' '{"declarations":[{"name":"f","distances":{"accumulator":"acc","callee":"shuf","name":"dists"}}]}' > "$tmp/dist_spec.json"
if zig run extract.zig -- "$tmp/dist_spec.json" "$tmp" "$tmp/dist.c" "$tmp/dist.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'f: unverified(IfStmt, 1)' "$tmp/err"

# X26: an unconsumed ReturnStmt fails unverified at its line.
printf 'x=a\nreturn' > "$tmp/ret.c"
printf '%s\n' '{"kind":"FunctionDecl","name":"f","start":0,"stop":10,"children":[{"kind":"BinaryOperator","op":"=","ty":"int","start":0,"stop":3,"children":[{"kind":"DeclRefExpr","name":"x","ty":"int","start":0,"stop":1},{"kind":"DeclRefExpr","name":"a","ty":"int","start":2,"stop":3}]},{"kind":"ReturnStmt","start":4,"stop":10}]}' > "$tmp/ret.jsonl"
printf '%s\n' '{"declarations":[{"name":"f","leaves":[{"from":"x","to":"x"},{"from":"a","to":"a"}],"rules":[{"lhs":"x","op":"=","name":"term","args":"x a"}]}]}' > "$tmp/ret_spec.json"
if zig run extract.zig -- "$tmp/ret_spec.json" "$tmp" "$tmp/ret.c" "$tmp/ret.jsonl" 2>"$tmp/err"; then exit 1; fi
grep -Fq 'f: unverified(ReturnStmt, 2)' "$tmp/err"

# 5. Real Clang++ C++17 smoke test (namespaces, methods, templates, inventory).
cat > "$tmp/host.cpp" <<'CPP'
namespace core {
struct Norm {
    bool eval_gpu(int axis_size, bool contig) {
        bool single = (axis_size <= 4096) && contig;
        return single;
    }
};
template <typename T> T scale(T w, T x) { return w * x; }
}
CPP
bash dump.sh --lang cpp --select '["core::Norm::eval_gpu","core::scale"]' "$tmp/host.cpp" > "$tmp/cpp.jsonl"
jq -s -e 'map(.name) == ["core::Norm::eval_gpu","core::scale"]' "$tmp/cpp.jsonl" >/dev/null
bash dump.sh --lang cpp --inventory --file host.cpp "$tmp/host.cpp" | grep -Fq $'host.cpp\t'

# 6. Real Clang Objective-C smoke test (ObjCMessageExpr selector normalization).
cat > "$tmp/bridge.m" <<'OBJC'
__attribute__((objc_root_class))
@interface Box
- (int)ping:(int)x;
@end
int run_objc(Box *b) { return [b ping:1]; }
OBJC
bash dump.sh --lang objc --select '["run_objc"]' "$tmp/bridge.m" | jq -e '.. | objects | select(.kind == "ObjCMessageExpr" and .selector == "ping:")' >/dev/null
