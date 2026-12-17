# Measure compiler-emitted Zig lines in Debug builds. Requires Zig 0.17.1.
require 'json'
require 'tmpdir'
require 'open3'
require 'set'
Dir.chdir(__dir__)
def run(*cmd)
  system(*cmd) || abort("failed: #{cmd.join(' ')}")
end

def instrument(ir, source)
  data = File.read(ir)
  files = {}
  data.scan(/^!(\d+) = !DIFile\(filename: "([^"]+)", directory: "([^"]*)"/) do |id, path, dir|
    files[id] = true if File.expand_path(path,dir) == File.expand_path(source)
  end
  abort "no debug file for #{source}" if files.empty?
  scopes = {}
  data.scan(/^!(\d+) = (?:distinct )?!DI(?:Subprogram|LexicalBlock(?:File)?)\(.*?file: !(\d+)/) do |id,file|
    scopes[id] = true if files[file]
  end
  lines = {}
  data.scan(/^!(\d+) = !DILocation\(line: (\d+), .*?scope: !(\d+)/) do |id,line,scope|
    lines[id] = line.to_i if scopes[scope] && line.to_i > 0
  end
  emitted = Set.new
  File.open(ir,'w') do |out|
    # LLVM puts the location after the closing bracket of a switch.
    data.gsub!(/^  switch [^\n]*\[\n[^\]]*\], !dbg !\d+/) { |inst| inst.tr("\n"," ") }
    data.each_line do |ins|
      id = ins[/!dbg !(\d+)/,1]
      if lines[id] && ins.start_with?('  ') && !ins.include?(' = phi ')
        emitted << lines[id]
        out.puts "  call void @ql_line(i32 #{lines[id]})"
      end
      out.write(ins)
    end
    out.puts 'declare void @ql_line(i32)'
  end
  abort "empty inventory for #{source}" if emitted.empty?
  emitted
end

def span_of(source, sub)
  i = source.index(sub) or abort("missing substring #{sub.inspect}")
  { start: i, stop: i + sub.bytesize }
end

Dir.mktmpdir do |d|
  File.write("#{d}/trace.c", <<~C)
    #include <stdio.h>
    void ql_line(unsigned n) {
      static unsigned char seen[65536];
      if(n < sizeof seen && !seen[n]) {
        seen[n]=1;
        fprintf(stderr,"QL_LINE %u\\n",n);
      }
    }
  C
  ['root.zig', 'extract.zig'].each do |source|
    ir = "#{d}/program.ll"
    exe = "#{d}/program"
    cmd = source == 'root.zig' ? ['test','tests.zig'] : ['build-exe',source]
    run('zig',*cmd,'-fllvm','-fno-emit-bin',"-femit-llvm-ir=#{ir}")
    emitted = instrument(ir,source)
    run('zig','build-exe',ir,"#{d}/trace.c",'-lc','-fcompiler-rt',"-femit-bin=#{exe}")
    hit = Set.new
    check = lambda do |args, success|
      out,err,status = Open3.capture3(exe,*args)
      abort err unless status.success? == success
      hit.merge(err.scan(/QL_LINE (\d+)$/).flatten.map(&:to_i))
      [out,err]
    end
    if source == 'root.zig'
      check.call([], true)
    else
      src_text = 'out[i]=w*T(x);acc+=shuf(acc,8);p=j+k;c={4,2,1};r=((m+3)+((m>>2)&1))>>2;bool ok=(n<=4096)&&contig;void tracked(){};z'
      src_path = "#{d}/demo.cpp"
      File.write(src_path, src_text)
      ref = ->(name) { { kind: 'DeclRefExpr', name: name }.merge(span_of(src_text, name)) }
      lit = ->(val) { { kind: 'IntegerLiteral', value: val }.merge(span_of(src_text, val)) }
      bin = ->(op, l, r, sub) { { kind: 'BinaryOperator', op: op, children: [l, r] }.merge(span_of(src_text, sub)) }
      lhs = { kind: 'ArraySubscriptExpr', children: [ref.call('out'), ref.call('i')] }.merge(span_of(src_text, 'out[i]'))
      cast_x = { kind: 'CXXFunctionalCastExpr', ty: 'T', children: [ref.call('x')] }.merge(span_of(src_text, 'T(x)'))
      assign_scale = bin.call('=', lhs, bin.call('*', ref.call('w'), cast_x, 'w*T(x)'), 'out[i]=w*T(x)')
      reduce = {
        kind: 'CompoundAssignOperator', op: '+=',
        children: [ref.call('acc'), { kind: 'CallExpr', children: [ref.call('shuf'), ref.call('acc'), lit.call('8')] }.merge(span_of(src_text, 'shuf(acc,8)'))]
      }.merge(span_of(src_text, 'acc+=shuf(acc,8)'))
      scale_decl = { kind: 'FunctionDecl', name: 'scale', children: [assign_scale, reduce] }.merge(span_of(src_text, 'out[i]=w*T(x);acc+=shuf(acc,8)'))
      plain_decl = { kind: 'FunctionDecl', name: 'plain', children: [bin.call('=', ref.call('p'), bin.call('+', ref.call('j'), ref.call('k'), 'j+k'), 'p=j+k')] }.merge(span_of(src_text, 'p=j+k'))
      table_decl = { kind: 'VarDecl', name: 'table', children: [{ kind: 'InitListExpr', children: [lit.call('4'), lit.call('2'), lit.call('1')] }.merge(span_of(src_text, '{4,2,1}'))] }.merge(span_of(src_text, 'c={4,2,1}'))
      round_expr = bin.call('>>',
        bin.call('+',
          bin.call('+', ref.call('m'), lit.call('3'), 'm+3'),
          bin.call('&', bin.call('>>', ref.call('m'), lit.call('2'), 'm>>2'), lit.call('1'), '(m>>2)&1'),
          '(m+3)+((m>>2)&1)'
        ),
        lit.call('2'),
        '((m+3)+((m>>2)&1))>>2'
      )
      round_decl = { kind: 'FunctionDecl', name: 'round_fn', children: [{ kind: 'VarDecl', name: 'r', children: [round_expr] }.merge(span_of(src_text, 'r=((m+3)+((m>>2)&1))>>2'))] }.merge(span_of(src_text, 'r=((m+3)+((m>>2)&1))>>2'))
      pred_expr = bin.call('&&',
        { kind: 'ParenExpr', children: [bin.call('<=', ref.call('n'), lit.call('4096'), 'n<=4096')] }.merge(span_of(src_text, '(n<=4096)')),
        ref.call('contig'),
        '(n<=4096)&&contig'
      )
      dispatch_decl = { kind: 'FunctionDecl', name: 'dispatch_fn', children: [{ kind: 'VarDecl', name: 'ok', children: [pred_expr] }.merge(span_of(src_text, 'bool ok=(n<=4096)&&contig'))] }.merge(span_of(src_text, 'bool ok=(n<=4096)&&contig'))
      tracked_decl = { kind: 'FunctionDecl', name: 'tracked', children: [] }.merge(span_of(src_text, 'void tracked(){}'))

      dump_path = "#{d}/dump.json"
      rows = [scale_decl, plain_decl, table_decl, round_decl, dispatch_decl].map { |n| JSON.generate(n) }
      File.write(dump_path, rows.join("\n") + "\n")

      spec = {
        lean_output: 'Out.lean',
        sites_output: 'Out.tsv',
        spans_output: 'Out.spans',
        header: "namespace Demo\n",
        footer: "end Demo\n",
        casts: [{ ty: 'T', field: 'T' }],
        declarations: [
          {
            name: 'scale',
            leaves: [{ from: 'w', to: 'w' }, { from: 'x', to: 'x' }],
            rules: [{ lhs: 'out[i]', op: '=', name: 'scaleTerm', args: 'w x' }],
            distances: { accumulator: 'acc', callee: 'shuf', name: 'dists' }
          },
          {
            name: 'plain',
            leaves: [{ from: 'j', to: 'j' }, { from: 'k', to: 'k' }],
            rules: [{ lhs: 'p', op: '=', name: 'plainTerm', args: 'j k' }]
          },
          { name: 'table', numbers: 'nums' },
          { name: 'round_fn', round_nearest_even: { var_name: 'r', input: 'm', name: 'roundVal' } },
          {
            name: 'dispatch_fn',
            predicates: [{
              var_name: 'ok', name: 'useSingle', args: 'small contig',
              atoms: [{ from: 'n<=4096', to: 'small' }, { from: 'contig', to: 'contig' }]
            }]
          }
        ]
      }
      spec_path = "#{d}/spec.json"
      File.write(spec_path, JSON.generate(spec))
      check.call([spec_path, d, src_path, dump_path], true)
      out_lean = File.read("#{d}/Out.lean")
      abort 'missing scaleTerm' unless out_lean.include?('def scaleTerm (op : Arithmetic α) (w x : α) := (op.mul w (op.T x))')
      abort 'missing dists' unless out_lean.include?('def dists : List Nat := [8]')
      abort 'missing plainTerm' unless out_lean.include?('def plainTerm (op : Arithmetic α) (j k : α) := (op.add j k)')
      abort 'missing nums' unless out_lean.include?('def nums : List Nat := [4, 2, 1]')
      abort 'missing roundVal' unless out_lean.include?('def roundVal (x : Nat) := (x + 3 + x / 4 % 2) / 4')
      abort 'missing useSingle' unless out_lean.include?('def useSingle (small contig : Bool) : Bool := (small && contig)')

      bad_dump = "#{d}/bad.json"
      File.write(bad_dump, JSON.generate({ kind: 'FunctionDecl', name: 'extra', start: 0, stop: 3 }) + "\n")
      _, err = check.call([spec_path, d, src_path, bad_dump], false)
      abort 'accepted unknown decl' unless err.include?('unknown declaration extra')

      bad_leaf_assign = bin.call('=', lhs, bin.call('*', ref.call('w'), ref.call('z'), 'w*T(x)'), 'out[i]=w*T(x)')
      bad_scale = { kind: 'FunctionDecl', name: 'scale', children: [bad_leaf_assign] }.merge(span_of(src_text, 'out[i]=w*T(x)'))
      File.write(bad_dump, JSON.generate(bad_scale) + "\n")
      _, err = check.call([spec_path, d, src_path, bad_dump], false)
      abort 'accepted unknown leaf' unless err.include?('scale: UnknownLeaf')

      bad_pred = { kind: 'FunctionDecl', name: 'dispatch_fn', children: [{ kind: 'VarDecl', name: 'ok', children: [ref.call('z')] }.merge(span_of(src_text, 'z'))] }.merge(span_of(src_text, 'z'))
      File.write(bad_dump, JSON.generate(bad_pred) + "\n")
      _, err = check.call([spec_path, d, src_path, bad_dump], false)
      abort 'accepted unknown pred atom' unless err.include?('dispatch_fn: UnknownPredicateAtom')

      File.write(bad_dump, rows[0..2].join("\n") + "\n")
      _, err = check.call([spec_path, d, src_path, bad_dump], false)
      abort 'accepted missing decls' unless err.include?('expected 5 declarations, got 3')

      # Span-only declarations (no lowering rules, predicates, numbers, or rounding) fail closed.
      span_spec = {
        lean_output: 'Out.lean',
        declarations: [{ name: 'tracked' }]
      }
      File.write("#{d}/span_spec.json", JSON.generate(span_spec))
      File.write(bad_dump, JSON.generate(tracked_decl) + "\n")
      _, err = check.call(["#{d}/span_spec.json", d, src_path, bad_dump], false)
      abort 'accepted span-only decl' unless err.include?('tracked: SpanOnlyDeclaration')

      abi_in = "#{d}/abi.jsonl"
      abi_out = "#{d}/abi.tsv"
      File.write(abi_in, [
        JSON.generate({ kind: 'RecordDecl', name: 'arr_', ty: '' }),
        JSON.generate({ kind: 'FunctionDecl', name: 'z_fn', ty: 'int (void)' }),
        JSON.generate({ kind: 'FunctionDecl', name: 'a_fn', ty: 'void (const int *)' }),
        JSON.generate({ kind: 'FunctionDecl', name: 'a_fn', ty: 'void (const int *)' })
      ].join("\n") + "\n")
      check.call(['--abi', abi_in, abi_out], true)
      abort 'wrong abi tsv' unless File.read(abi_out) == "a_fn\tvoid (const int *)\nz_fn\tint (void)\n"

      File.write(abi_in, [
        JSON.generate({ kind: 'FunctionDecl', name: 'a_fn', ty: 'void (const int *)' }),
        JSON.generate({ kind: 'FunctionDecl', name: 'a_fn', ty: 'void (int *)' })
      ].join("\n") + "\n")
      _, err = check.call(['--abi', abi_in, abi_out], false)
      abort 'accepted conflicting sig' unless err.include?('conflicting signature for a_fn')
    end
    printf "%s: %d/%d (%.2f%%), missed %s\n",source,hit.size,emitted.size,100.0*hit.size/emitted.size,(emitted-hit).to_a.inspect
    abort 'below 95% line coverage' if hit.size*100 < emitted.size*95
  end
end
