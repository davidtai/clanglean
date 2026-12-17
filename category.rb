# Classify Clang AST node kinds emitted by inventory.jq for C, C++, and Objective-C.
module ClangLean
  EXTENSION = '.c'
  EXTENSIONS = %w[.c .h .cc .cpp .cxx .hpp .m .mm].freeze

  def self.category(kind, op)
    case kind
    when 'IfStmt', 'SwitchStmt', 'ConditionalOperator', 'CaseStmt', 'DefaultStmt' then 'branch'
    when 'ForStmt', 'WhileStmt', 'DoStmt', 'CXXForRangeStmt' then 'loop'
    when 'ArraySubscriptExpr' then 'bounds'
    when 'InitListExpr', 'CXXScalarValueInitExpr', 'CXXTemporaryObjectExpr' then 'initialization'
    when 'LambdaExpr', 'BlockExpr' then 'closure'
    when 'BinaryOperator'
      return 'predicate' if %w[== != >= <= > < || &&].include?(op)
      op == '=' ? 'assignment' : 'arithmetic'
    when 'CompoundAssignOperator', 'UnaryOperator' then 'arithmetic'
    when 'ImplicitCastExpr' then 'cast'
    when 'CXXBoolLiteralExpr', 'CXXNullPtrLiteralExpr' then nil
    when /CastExpr$/, 'CXXUnresolvedConstructExpr' then 'cast'
    when /CallExpr$/, 'CXXConstructExpr', 'ObjCMessageExpr' then 'call'
    when 'ReturnStmt', 'BreakStmt', 'ContinueStmt' then 'control'
    when /(Decl|Attr|Comment|Literal)$/, /^(Compound|Decl|Null|Attributed)Stmt$/,
         /^(DeclRef|Member|Paren|Constant|CXXThis|CXXBindTemporary|MaterializeTemporary|DependentScopeDeclRef|CXXDependentScopeMember|UnresolvedLookup|UnresolvedMember|ExtVectorElement|SubstNonTypeTemplateParm|UnaryExprOrTypeTrait)Expr$/, 'ExprWithCleanups'
      nil
    else 'unknown'
    end
  end

  def self.classify(kind, op, text)
    group = category(kind, op)
    return group unless group == 'call'
    callee = text.split('(', 2).first.to_s.strip
    return 'cast' if callee.match?(/(?:^|::)(?:static_cast|reinterpret_cast|const_cast|bit_cast)(?:<|$)/)
    group
  end
end
