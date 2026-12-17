# Extract function call sites from preprocessed Clang JSON AST bodies.
def strip_expr:
  if (.kind == "ImplicitCastExpr" or .kind == "ParenExpr" or .kind == "MaterializeTemporaryExpr" or .kind == "ExprWithCleanups" or .kind == "CXXBindTemporaryExpr") and ((.inner // []) | length == 1) then
    .inner[0] | strip_expr
  else . end;

def collect_calls:
  (if (.kind == "CallExpr" or .kind == "CXXMemberCallExpr") and ((.inner // []) | length >= 1) then
    (.inner[0] | strip_expr | (.referencedDecl.name // .name // "")) as $c |
    if $c != "" and ($call_prefix == "" or ($c | startswith($call_prefix))) then $c else empty end
   else empty end),
  (.inner[]? | collect_calls);

def walk_fns($ns):
  if .kind == "TranslationUnitDecl" or .kind == "LinkageSpecDecl" then
    .inner[]? | walk_fns($ns)
  elif .kind == "NamespaceDecl" or .kind == "CXXRecordDecl" or .kind == "RecordDecl" then
    (if (.name // "") != "" then (if $ns == "" then .name else $ns + "::" + .name end) else $ns end) as $next |
    .inner[]? | walk_fns($next)
  elif (.kind == "FunctionDecl" or .kind == "CXXMethodDecl") and (.isImplicit != true) and ((.name // "") != "") then
    ([.inner[]? | select(.kind == "CompoundStmt")] | length > 0) as $has_body |
    if $has_body then
      (if $ns == "" then .name else $ns + "::" + .name end) as $fn |
      ([.inner[]? | select(.kind == "CompoundStmt") | collect_calls] | unique | sort) as $calls |
      if ($calls | length) > 0 then
        {fn: $fn, file: $file, calls: $calls}
      else empty end
    else empty end
  else
    empty
  end;

walk_fns("")
