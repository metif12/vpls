module analysis

import modules.hir { Span }
import modules.testkit.semantic { LocalModel, ProjectEditor }
import modules.task { Cancellation }

fn test_module_paths_edit_only_the_active_segment() {
	cases := {
		'import |':                    'import lib.io'
		'import lib.|':                'import lib.io'
		'import li|wrong.io as api':   'import lib.io as api'
		'import lib./*中*/i|x { X }':  'import lib./*中*/io { X }'
		'$if linux { import lib.i| }': '$if linux { import lib.io }'
		'import lib.io as al|':        ''
		'import lib.io { Na| }':       ''
		'import /*中*/ |':             'import /*中*/ lib.io'
		'import lib. /*中*/ |':        'import lib. /*中*/ io'
		'import lib./*中*/|':          'import lib./*中*/io'
		'import lib. /* /* open */|':  ''
		'import lib. /*unfinished |':  ''
		'import lib. // |':            ''
		'import \n|fn main() {}':      ''
	}
	for marked, expected in cases {
		offset := marked.index('|')?
		content := marked.replace('|', '')
		model := LocalModel.new(content)!
		source := model.project.source(model.id)?
		query := source.module_path_at(offset) or {
			assert expected == '', marked
			continue
		}
		path := 'lib.io'
		assert path.starts_with(query.prefix)
		name := query.insertion(path)?
		edited := content[..query.start] + name + content[query.end..]
		assert edited == expected, marked
	}
}

fn project_completions(marked string, limit int) !Completions {
	at := marked.index('|') or { return error('missing cursor') }
	model := LocalModel.new(marked.replace('|', ''))!
	source := model.project.source(model.id) or { return error(marked) }
	query := CompletionQuery.at(source, at) or { return error(marked) }
	return query.complete(model.project, limit)
}

fn test_global_and_module_completions_share_the_selector_budget() {
	library := [
		'__global ( lib Worker; worker Worker )',
		'pub struct Worker { pub: number int }',
		'pub fn (w Worker) ping() {}',
		'pub fn (w Worker) touch() {}',
		'pub fn touch() {}',
	].join('\n')
	content := 'import lib\nfn main() { lib.touch()\n _ = worker }'
	editor, snapshot := ProjectEditor.open(content, library)!
	at := content.index('touch()')?
	source := snapshot.source(editor.app)?
	query := CompletionQuery.at(source, at)?
	all := query.complete(snapshot, 8)!
	names := ['Worker', 'number', 'ping', 'touch']
	assert all.candidates.map(it.name) == names
	assert all.candidates.last().kind == .function
	assert !all.incomplete
	some := query.complete(snapshot, 2)!
	assert some.candidates.map(it.name) == names[..2]
	assert some.incomplete
	prefix := content.index('worker')? + 3
	bare := CompletionQuery.at(source, prefix)?
	assert bare.complete(snapshot, 1)!.candidates.map(it.name) == ['worker']
}

fn test_iterator_comparison_uses_the_next_method_result() {
	header := [
		'enum Tone { red }',
		'type Shades = []Tone',
		'struct Stream[T] {}',
		'fn (mut s Stream[T]) next() ?T { return none }',
		'interface Source { next() ?Tone }',
		'struct Plain {}',
		'fn (s Plain) next() Tone { return .red }',
		'struct NeedsArg {}',
		'fn (s NeedsArg) next(n int) ?Tone { return none }',
	].join('\n')
	cases := {
		'Stream[Tone]': true
		'Source':       true
		'[]Tone':       true
		'&Shades':      true
		'Plain':        false
		'NeedsArg':     false
	}
	for typ, valid in cases {
		body := 'for value in stream { if value in [.|] {} }'
		source := '${header}\nfn f(stream ${typ}) { ${body} }'
		result := project_completions(source, 1)!
		names := if valid { ['red'] } else { []string{} }
		assert result.candidates.map(it.name) == names, typ
	}
}

fn test_record_completion_respects_the_current_literal_and_result_budget() {
	header := 'struct Pair { left int\n right int }\n' +
		'struct Row { pair Pair\n right int }\nfn f(local int) { _ := '
	cases := {
		'Pair{left: 1, |: 2}':                    'right'
		'Pair{left: 1, |}':                       'right'
		'Pair{ |\nright: 2 }':                    'left'
		'Row{pair: Pair{left: 1\n |}, right: 2}': 'right'
		'Pair{...base, left: 1, |}':              'right'
		'Pair{left: 1\n ri|':                     'right'
		'Pair{left: 1, right: 2, |}':             ''
		'Pair{left: 1, l|eft: 2}':                ''
		'Pair{left: lo|}':                        'local'
		'Pair{1, lo|}':                           'local'
		'Pair{lo|, 2}':                           'local'
		'Unknown{f|}':                            ''
	}
	for literal, expected in cases {
		found := project_completions(header + literal + '\n}', 1)!
		names := if expected == '' { []string{} } else { [expected] }
		assert found.candidates.map(it.name) == names, literal
		assert !found.incomplete, literal
	}
}

fn test_call_fields_follow_the_formal_and_the_active_argument() {
	header := [
		'struct Pair { first int\n second int }',
		'fn take(n int, p Pair) {}',
		'fn infer[T](n T, p T) {}',
		'fn (p Pair) apply(n int, other Pair) {}',
		'fn many(p ...Pair) {}',
		'fn gather[T](values ...T) {}',
		'fn parts[T, U](a T, pair T, rest U) {}',
		'fn fixed[T](pair Pair, rest T) {}',
		'fn maybe(p ?&Pair) {}',
		'fn indirect(p &&Pair) {}',
		'fn mix(p Pair, n int) {}',
		'fn work(p Pair, first int) {',
	].join('\n') + '\n'
	cases := {
		'take(1, |)':                        'first,second'
		'take(, f|)':                        'first'
		'take(1,, f|)':                      ''
		'mix(fi|rst: 0, 7)':                 'first'
		'mix(first: 0, sec|ond: 1, 7)':      'second'
		'mix(first: 0, fi|rst)':             ''
		'indirect(|)':                       ''
		'take(1, fi|rst)':                   'first'
		'take(1, first: 1, |)':              'second'
		'take(1, first: 1\n se|)':           'second'
		'take(1, |: 1, second: 2)':          'first'
		'take(1, first: 1\n |: 2)':          'second'
		'take(1, first: 1, |: 2)':           'second'
		'take(1, first: 1, second: 2, |)':   ''
		'take(1, first: |first)':            ''
		'take(1, first: 1) |':               ''
		'take(|, p)':                        ''
		'take(1 + fi|rst, p)':               ''
		'take(1, first: take(1, fi|rst))':   'first'
		'fixed(fi|rst, missing)':            'first'
		'parts(p, fi|rst, missing)':         'first'
		'infer(first: 1, se|cond, p)':       'second'
		'fixed(fi|rst, 7)':                  'first'
		'parts(p, fi|rst, 7)':               'first'
		'parts(1, fi|rst, p)':               ''
		'infer(fi|rst, p)':                  'first'
		'infer(fi|rst, 7)':                  ''
		'infer(p, fi|rst)':                  'first'
		'infer[Pair](p, |)':                 'first,second'
		'p.apply(1, |)':                     'first,second'
		'Pair.apply(p, 1, |)':               ''
		'cb := Pair.apply\n cb(p, 1, |)':    'first,second'
		'gather(p, |)':                      'first,second'
		'many(p, |)':                        'first,second'
		'maybe(|)':                          'first,second'
		'callback := take\n callback(1, |)': 'first,second'
		'take := 0\n take(1, |)':            ''
	}
	for expression, labels in cases {
		found := project_completions(header + expression + '\n}', 32)!
		fields := found.candidates.filter(it.kind == .field)
		assert fields.map(it.name).join(',') == labels, expression
	}
}

fn test_field_and_value_alternatives_respect_the_formal_and_budget() {
	header := 'struct Pair { first int }\nfn mix(p Pair, n int) {}\n' +
		'fn f(first int) { '
	input := header + 'mix(fi|rst, 7) }'
	both := project_completions(input, 2)!
	assert both.candidates.map(it.kind) == [.field, .variable]
	limited := project_completions(input, 1)!
	assert limited.candidates.map(it.kind) == [.field]
	assert limited.incomplete
	next := project_completions(header + 'mix(first: 0, fi|rst) }', 2)!
	assert next.candidates.map(it.kind) == [.variable]
	unknown := project_completions(header + 'other(first: 0, fi|rst) }', 2)!
	assert unknown.candidates.map(it.kind) == [.variable]
}

fn completion_case(marked string, expected []string) !Completions {
	offset := marked.index('|') or { return error('missing cursor') }
	content := marked.replace('|', '')
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		panic('missing completion source')
	}
	found := source.completions(offset, 128)!
	assert found.candidates.map(it.name) == expected, marked
	assert !found.incomplete
	assert model.file.text.content == content
	return found
}

fn test_completion_respects_order_shadowing_and_duplicates() {
	cases := {
		'fn f(alpha int) { use(a|) }':                'alpha'
		'fn f(alpha int) { use(|)\nbeta := 1 }':      'alpha'
		'fn f(alpha int) { beta := 1\nuse(|) }':      'alpha,beta'
		'fn f(alpha int) { { alpha := 1\nuse(|) } }': 'alpha'
		'fn f(alpha int) { alpha := 1\nuse(|) }':     ''
		'fn f(alpha int) { { beta := 1 }\nuse(|) }':  'alpha'
		'fn f(alpha int) { beta := use(|) }':         'alpha'
	}
	for source, names in cases {
		expected := if names.len == 0 { []string{} } else { names.split(',') }
		completion_case(source, expected)!
	}
}

fn test_completion_replaces_whole_name_and_only_matches_typed_prefix() {
	found := completion_case('fn f(value int) { use(va|wrong) }', ['value'])!
	assert found.range == Span{22, 29}
	completion_case('fn f(value int) { use(V|) }', [])!
	completion_case('fn f(@type int) { use(@ty|) }', ['type'])!
	completion_case('fn f(value int) { use(|wrong) }', ['value'])!
}

fn test_completion_recovers_empty_and_incomplete_expressions() {
	sources := [
		'fn f(value int) { | }',
		'fn f(value int) { use(|) }',
		'fn f(value int) { use(|',
		'fn f(value int) { next := |',
		'fn f(value int) {\n|',
		'fn f(value int) { return | }',
		'fn f(value int) { if true {}| }',
		'fn f(value int) { use(va|',
		'fn f(value int) { use(items[|]) }',
		"fn f(value int) { use('text'[|]) }",
		'fn f(value int) { use(table[items[|]]) }',
		'fn f(value int) { use(items[|',
		'fn f(value int) { use(items[|..]) }',
		'fn f(value int) { use(items[..|]) }',
		'fn f(value int) { use([|]) }',
		'fn f(value int) { use(1+|) }',
	]
	for source in sources {
		completion_case(source, ['value'])!
	}
}

fn test_completion_obeys_closure_loop_guard_and_implicit_scopes() {
	cases := {
		'fn f(it int, items []int) { items.map(i|t) }':       'items'
		'fn f(it int, items []int) { items.map(|) }':         'items'
		'fn f(a int, items []int) { items.sort(a|) }':        ''
		'fn f(value int) { cb := fn () { use(|) } }':         ''
		'fn f(value int) { cb := fn [value] () { use(|) } }': 'value'
		'fn f() { for item in items { use(|) } }':            'item'
		'fn f() { for item in use(|) {} }':                   ''
		'fn f() { if item := maybe() { use(|) } }':           'item'
		'fn f() { maybe() or { use(|) } }':                   'err'
		'fn f() { use([]int{len: 3, init: |}) }':             'index'
	}
	for source, names in cases {
		expected := if names.len == 0 { []string{} } else { names.split(',') }
		completion_case(source, expected)!
	}
}

fn test_completion_rejects_unmodeled_or_nonvalue_contexts() {
	sources := [
		'fn f(value int) { value.fi|eld }',
		'fn f(field int) { value.fi|eld }',
		'fn f(value int) { value.| }',
		'fn f(value int) { use(.|) }',
		'fn f(value int) { local := Va|lue{} }',
		'fn f(value int) { loca|l := 1 }',
		'fn f(para|meter int) {}',
		'fn f(value Va|lue) {}',
		'fn f(value int) { /* | */ }',
		'fn f(value int) { // |\n}',
		"fn f(value int) { use('va|') }",
		'fn f(value int) { asm amd64 { | } }',
		'import va|lue\nfn f(value int) {}',
		'fn f[T](value T) { use(T|) }',
	]
	for source in sources {
		completion_case(source, [])!
	}
	completion_case('fn f(value int) { use(items.map(|)) }', ['value'])!
	completion_case('fn f(value int) { \$if debug { use(|) } }', ['value'])!
	completion_case("fn f(value int) { use('\${va|}') }", ['value'])!
}

fn test_completion_bounds_results_and_rejects_invalid_positions() {
	model := LocalModel.new('fn f(alpha int, beta int) { use() }')!
	source := model.project.source(model.id) or {
		panic('missing completion source')
	}
	offset := model.file.text.content.index(') }')?
	limited := source.completions(offset, 1)!
	assert limited.candidates.len == 1
	assert limited.candidates[0].name == 'alpha'
	assert limited.incomplete
	exact := source.completions(offset, 2)!
	assert exact.candidates.len == 2
	assert !exact.incomplete
	for point in [-1, model.file.text.content.len + 1] {
		if _ := source.completions(point, 128) {
			assert false
		}
	}
	if _ := source.completions(offset, 0) {
		assert false
	}
}

fn test_cancelled_completion_rejects_warm_source_facts() {
	content := 'fn f(value int) { use(va) }'
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	offset := content.index('va)')? + 2
	before := source.completions(offset, 128)!
	assert before.candidates[0].name == 'value'
	mut token := &Cancellation{}
	token.cancel()
	source.completions(offset, 128, token: token) or {
		assert err.msg() == 'request cancelled'
		assert source.completions(offset, 128)! == before
		return
	}
	assert false
}

fn test_completion_applied_candidates_keep_the_nearest_binding() {
	content := 'fn f(alpha int, beta int) {\n' +
		'{ alpha := 1\nuse() }\n}'
	model := LocalModel.new(content)!
	source := model.project.source(model.id) or {
		panic('missing completion source')
	}
	offset := content.index(') }')?
	found := source.completions(offset, 128)!
	expected := {
		'alpha': content.index('alpha :=')?
		'beta':  content.index('beta int')?
	}
	model.verify_completion(found, expected)!
}

fn test_completion_retains_function_signatures_during_isolated_recovery() {
	content := 'struct Row {}\nfn before(ignored int) { use(ignored) }\n' +
		'fn (row Row) f(value int) { use(|) }\n' +
		'fn after(unrelated int) { use(unrelated) }'
	completion_case(content, ['row', 'value'])!
	completion_case('fn f() { use(fn [unknown] () { use(|) }) }', [])!
}
