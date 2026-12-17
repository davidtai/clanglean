require_relative 'category'

abort 'extension' unless ClangLean::EXTENSION == '.c'
abort 'extensions' unless (%w[.c .h .cpp .m] - ClangLean::EXTENSIONS).empty?
{
  'IfStmt'=>'branch', 'CXXForRangeStmt'=>'loop', 'ArraySubscriptExpr'=>'bounds',
  'InitListExpr'=>'initialization', 'LambdaExpr'=>'closure', 'CompoundAssignOperator'=>'arithmetic',
  'ImplicitCastExpr'=>'cast', 'CStyleCastExpr'=>'cast', 'CXXStaticCastExpr'=>'cast',
  'CallExpr'=>'call', 'CXXMemberCallExpr'=>'call', 'ObjCMessageExpr'=>'call',
  'ReturnStmt'=>'control', 'VarDecl'=>nil, 'UnaryExprOrTypeTraitExpr'=>nil, 'FutureNode'=>'unknown'
}.each do |kind, expected|
  abort kind unless ClangLean.category(kind, nil) == expected
end
{'='=>'assignment','&&'=>'predicate','+'=>'arithmetic'}.each do |op, expected|
  abort op unless ClangLean.category('BinaryOperator', op) == expected
end
abort 'static_cast' unless ClangLean.classify('CallExpr', nil, 'static_cast<float>(x)') == 'cast'
abort 'reinterpret_cast' unless ClangLean.classify('CallExpr', nil, 'reinterpret_cast<const int*>(p)') == 'cast'
abort 'const_cast' unless ClangLean.classify('CallExpr', nil, 'const_cast<void*>(p)') == 'cast'
abort 'bit_cast' unless ClangLean.classify('CallExpr', nil, 'std::bit_cast<uint32_t>(x)') == 'cast'
abort 'zig @as must not be cast' unless ClangLean.classify('CallExpr', nil, '@as(u32, x)') == 'call'
abort 'zig @truncate must not be cast' unless ClangLean.classify('CallExpr', nil, '@truncate(x)') == 'call'
abort 'plain call' unless ClangLean.classify('CallExpr', nil, 'mlx_add(a, b)') == 'call'
abort 'objc msg' unless ClangLean.classify('ObjCMessageExpr', nil, '[b ping:1]') == 'call'
abort 'non-call' unless ClangLean.classify('BinaryOperator', '*', 'x * y') == 'arithmetic'
