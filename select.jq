include "normalize";
# Select named declarations from a Clang JSON AST (supporting C, C++ namespaces/classes,
# and primary FunctionTemplateDecl unwrapping).
def unwrap_primary:
  if .kind == "FunctionTemplateDecl" then
    [.inner[]? | select(.kind == "FunctionDecl" and ([.inner[]?.kind] | index("TemplateArgument") | not))]
    | if length == 1 then .[0] else error("ambiguous primary template") end
  else . end;

def walk_decls($ns):
  if .kind == "TranslationUnitDecl" or .kind == "LinkageSpecDecl" then
    .inner[]? | walk_decls($ns)
  elif .kind == "NamespaceDecl" or .kind == "CXXRecordDecl" or .kind == "RecordDecl" then
    (if (.name // "") != "" then (if $ns == "" then .name else $ns + "::" + .name end) else $ns end) as $next |
    .inner[]? | walk_decls($next)
  else
    (.name // "") as $short |
    (if $ns == "" then $short else $ns + "::" + $short end) as $qual |
    if ((($names | index($qual)) != null) or (($names | index($short)) != null))
       and (($templates_only | not) or .kind == "FunctionTemplateDecl")
       and (.isImplicit != true)
    then
      unwrap_primary | node | . + {name: (if ($names | index($qual)) != null then $qual else $short end)}
    else empty end
  end;

walk_decls("")
