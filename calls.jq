# Extract function call sites from preprocessed Clang JSON AST bodies and
# top-level initializers. Entire callee expressions are resolved: calls whose
# callee is not a direct FunctionDecl/CXXMethodDecl are reported as unresolved.
def line_of($off):
  if $src != null and $off != null then ($src[0:$off] | [splits("\n")] | length) else 1 end;

def strip_expr:
  if (.kind == "ImplicitCastExpr" or .kind == "ParenExpr" or .kind == "MaterializeTemporaryExpr" or .kind == "ExprWithCleanups" or .kind == "CXXBindTemporaryExpr") and ((.inner // []) | length == 1) then
    .inner[0] | strip_expr
  else . end;

def callee_ref($call_kind):
  ((((.inner // [])[0] // {kind: ""}) | strip_expr)) as $c |
  if ($c.kind == "DeclRefExpr") and (($c.referencedDecl.kind // "") == "FunctionDecl" or ($c.referencedDecl.kind // "") == "CXXMethodDecl") and (($c.referencedDecl.name // "") != "") then
    {kind: "direct", name: ($c.referencedDecl.name // "")}
  elif ($call_kind == "CXXMemberCallExpr") and ($c.kind == "MemberExpr") and (($c.name // "") != "") then
    {kind: "direct", name: ($c.name // "")}
  else {kind: "indirect", name: ""} end;

def collect_calls:
  (if (.kind == "CallExpr" or .kind == "CXXMemberCallExpr") then
    (.kind) as $call_kind |
    (.range.begin.offset // .loc.offset) as $off |
    (callee_ref($call_kind)) as $r |
    if $r.kind == "direct" and ($call_prefix == "" or ($r.name | startswith($call_prefix))) then
      {calls: [$r.name], unresolved: []}
    elif $r.kind == "indirect" then
      {calls: [], unresolved: [{kind: "indirect_call", line: line_of($off)}]}
    else
      {calls: [], unresolved: []}
    end
   else empty end),
  (if (.kind == "DeclRefExpr") and ((.referencedDecl.kind // "") == "FunctionDecl" or (.referencedDecl.kind // "") == "CXXMethodDecl") and ((.referencedDecl.name // "") != "")
     and ($call_prefix == "" or (.referencedDecl.name | startswith($call_prefix))) then
     {calls: [.referencedDecl.name], unresolved: []}
   else empty end),
  (.inner[]? | collect_calls);

def merge_records:
  reduce .[] as $item ({calls: [], unresolved: []};
    {calls: (.calls + $item.calls), unresolved: (.unresolved + $item.unresolved)});

def emit($fn):
  merge_records as $r |
  ($r.calls | unique | sort) as $calls |
  ($r.unresolved | unique) as $unresolved |
  if (($calls | length) > 0) or (($unresolved | length) > 0) then
    {fn: $fn, file: $file, calls: $calls, unresolved: $unresolved}
  else empty end;

def walk_fns($ns):
  if .kind == "TranslationUnitDecl" or .kind == "LinkageSpecDecl" then
    .inner[]? | walk_fns($ns)
  elif .kind == "NamespaceDecl" or .kind == "CXXRecordDecl" or .kind == "RecordDecl" then
    (if (.name // "") != "" and .isImplicit != true then (if $ns == "" then .name else $ns + "::" + .name end) else $ns end) as $next |
    .inner[]? | walk_fns($next)
  elif (.kind == "FunctionDecl" or .kind == "CXXMethodDecl") and (.isImplicit != true) and ((.name // "") != "") then
    ([.inner[]? | select(.kind == "CompoundStmt")] | length > 0) as $has_body |
    if $has_body then
      (if $ns == "" then .name else $ns + "::" + .name end) as $fn |
      ([.inner[]? | select(.kind == "CompoundStmt") | collect_calls] | emit($fn))
    else empty end
  elif .kind == "VarDecl" and (.isImplicit != true) then
    (.name // "") as $v |
    ([.inner[]? | select(.kind != "ParmVarDecl") | collect_calls] | emit("<init>:" + $v))
  else
    empty
  end;

walk_fns("")
