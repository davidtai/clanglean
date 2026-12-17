# Only declarations originating in the main file. Headers can share offsets.
# ImplicitCastExpr is kept even when isImplicit is true so implicit precision
# conversions are accounted for.
def kept:
  .isImplicit != true or .kind == "ImplicitCastExpr";
def walk_source:
  (.range.begin.expansionLoc // .range.begin) as $a |
  (.range.end.expansionLoc // .range.end) as $b |
  (if $a.offset != null and $b.offset != null and ($a.includedFrom == null) and ($b.includedFrom == null)
     and $a.offset >= $base then
    [$file, ($a.offset - $base), ($b.offset+$b.tokLen - $base), .kind, (.opcode//"")] | @tsv
   else empty end),
  (.inner[]? | select(kept) | walk_source);
.inner[] | select(.loc.offset != null and .loc.includedFrom == null and kept)
| walk_source
