# ClangLean

ClangLean is a generic C, C++, and Objective-C Clang-JSON AST frontend that
invokes Clang (`clang` / `clang++`), normalizes Clang JSON ASTs, extracts ABI
declarations and call sites, classifies AST nodes, mutates source fixtures,
and lowers grouped arithmetic, Boolean dispatch predicates, numeric tables,
rounding expressions, and reduction distances into Lean 4 terms driven by a
consumer-supplied JSON specification.

## Components

- `root.zig`: shared Clang-JSON AST library (`parse`, `Node`, `predicate`,
  `arithmetic`, `compactSource`, `Call`, `Rule`, `Context`, `Node.collectCalls`).
- `extract.zig`: generic JSON-spec-driven CLI extractor
  (`extract <spec.json> <out_dir> <source1> <dump1> [...]` and
  `extract --abi <abi_dump.jsonl> <out.tsv>`).
- `dump.sh`: invokes `clang` / `clang++` with `-fsyntax-only -Xclang -ast-dump=json`
  for `--lang c` (default `c11`), `--lang cpp` (default `c++17`), or
  `--lang objc` (`-x objective-c -fobjc-arc`), supporting `-I`, `-isystem`,
  `-D`, `--std`, `--prefix`, `--call-prefix`, `--select`, `--templates-only`,
  `--abi-decls`, `--calls`, `--filter`, `--inventory`, `--file`, and `--base`.
- `normalize.jq`, `select.jq`, `abi.jq`, `calls.jq`, `inventory.jq`: generic
  Clang-JSON filters.
- `category.rb`: defines `ClangLean::EXTENSION`, `ClangLean::EXTENSIONS`,
  `ClangLean.category(kind, op)`, and `ClangLean.classify(kind, op, text)`.
- `mutate.sh`: literal substring source mutator that fails if the target site
  is missing.

## C/C++/ObjC subset & fail-closed guarantees

- **C11 ABI extraction:** `FunctionDecl` + `ParmVarDecl` (preserving `const`,
  pointers, and function-pointer callbacks), `RecordDecl`/`CXXRecordDecl` +
  `FieldDecl`, `EnumDecl` + `EnumConstantDecl`, `TypedefDecl`/`TypeAliasDecl`,
  and preprocessed `CallExpr` attribution (`--calls`).
- **C++17 host subset:** `NamespaceDecl`, `CXXRecordDecl`, `CXXMethodDecl`,
  `FunctionTemplateDecl` primary unwrapping, transparent temporary wrappers
  (`MaterializeTemporaryExpr`, `ExprWithCleanups`, `CXXBindTemporaryExpr`,
  `ConstantExpr`), `CXXMemberCallExpr` spellings, explicit casts
  (`CStyleCastExpr`, `CXXStaticCastExpr`, `CXXFunctionalCastExpr`,
  `CXXReinterpretCastExpr`, `CXXConstCastExpr`), and Boolean dispatch
  predicates. Unmodeled C++ constructs (`CXXThrowExpr`, `CXXTryStmt`,
  `CXXDynamicCastExpr`, `LambdaExpr`) fail closed.
- **Objective-C:** `ObjCMessageExpr` normalization (`selector`) and
  classification.

## Tests & coverage

Run `zig test tests.zig`, `ruby coverage.rb`, `bash test-filters.sh`, and
`ruby test-category.rb` with Zig 0.17.1, Clang, Ruby, and `jq`. `coverage.rb`
requires at least 95% emitted Debug line coverage across `root.zig` and
`extract.zig`.
