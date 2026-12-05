module analysis

import modules.hir { Span }
import modules.testkit.semantic { LocalModel }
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
		offset := header.len + literal.index('|')?
		model := LocalModel.new(header + literal.replace('|', '') + '\n}')!
		source := model.project.source(model.id)?
		query := CompletionQuery.at(source, offset)?
		found := query.complete(model.project, 1)!
		names := if expected == '' { []string{} } else { [expected] }
		assert found.candidates.map(it.name) == names, literal
		assert !found.incomplete, literal
	}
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
