# Extract C/C++ ABI declarations (functions, records, enums, typedefs) from Clang JSON AST.
def span_begin: (.range.begin.expansionLoc // .range.begin);
def span_end: (.range.end.expansionLoc // .range.end);

def match_prefix($short; $qual):
  ($prefix == "") or ($short | startswith($prefix)) or ($qual | startswith($prefix));

def walk_abi($ns):
  if .kind == "TranslationUnitDecl" or .kind == "LinkageSpecDecl" then
    .inner[]? | walk_abi($ns)
  elif .kind == "NamespaceDecl" then
    (if (.name // "") != "" then (if $ns == "" then .name else $ns + "::" + .name end) else $ns end) as $next |
    .inner[]? | walk_abi($next)
  elif .isImplicit == true then
    empty
  elif .kind == "FunctionDecl" and ((.name // "") != "") then
    .name as $short |
    (if $ns == "" then $short else $ns + "::" + $short end) as $qual |
    if match_prefix($short; $qual) then
      {
        kind: "FunctionDecl",
        name: $short,
        qual_name: $qual,
        ty: (.type.qualType // ""),
        variadic: (.variadic // false),
        storage: (.storageClass // ""),
        params: [.inner[]? | select(.kind == "ParmVarDecl") | {name: (.name // ""), ty: (.type.qualType // "")}],
        has_body: ([.inner[]? | select(.kind == "CompoundStmt")] | length > 0),
        start: (span_begin.offset // 0),
        stop: ((span_end.offset // 0) + (span_end.tokLen // 0))
      }
    else empty end
  elif (.kind == "RecordDecl" or .kind == "CXXRecordDecl") and .completeDefinition == true and ((.name // "") != "") then
    .name as $short |
    (if $ns == "" then $short else $ns + "::" + $short end) as $qual |
    if match_prefix($short; $qual) then
      {
        kind: .kind,
        name: $short,
        qual_name: $qual,
        tag: (.tagUsed // ""),
        fields: [.inner[]? | select(.kind == "FieldDecl") | {name: (.name // ""), ty: (.type.qualType // "")}],
        start: (span_begin.offset // 0),
        stop: ((span_end.offset // 0) + (span_end.tokLen // 0))
      }
    else empty end
  elif .kind == "EnumDecl" and ((.name // "") != "") then
    .name as $short |
    (if $ns == "" then $short else $ns + "::" + $short end) as $qual |
    if match_prefix($short; $qual) then
      {
        kind: "EnumDecl",
        name: $short,
        qual_name: $qual,
        constants: [.inner[]? | select(.kind == "EnumConstantDecl") | (.name // "")],
        start: (span_begin.offset // 0),
        stop: ((span_end.offset // 0) + (span_end.tokLen // 0))
      }
    else empty end
  elif (.kind == "TypedefDecl" or .kind == "TypeAliasDecl") and ((.name // "") != "") then
    .name as $short |
    (if $ns == "" then $short else $ns + "::" + $short end) as $qual |
    if match_prefix($short; $qual) then
      {
        kind: .kind,
        name: $short,
        qual_name: $qual,
        ty: (.type.qualType // ""),
        start: (span_begin.offset // 0),
        stop: ((span_end.offset // 0) + (span_end.tokLen // 0))
      }
    else empty end
  else
    empty
  end;

walk_abi("")
