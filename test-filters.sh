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
[[ $actual == $'input.c\t0\t13\tFunctionDecl\t\ninput.c\t4\t9\tBinaryOperator\t-' ]]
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
jq -s -e 'length == 1 and .[0].fn == "test_smoke" and .[0].calls == ["demo_add","demo_new_managed"]' "$tmp/calls.jsonl" >/dev/null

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
