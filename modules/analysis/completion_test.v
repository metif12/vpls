module analysis

import modules.hir { Span }
import modules.testkit.semantic { LocalModel }

fn completion_case(marked string, expected []string) !Completions {
	offset := marked.index('|') or { return error('missing cursor') }
	content := marked.replace('|', '')
	model := LocalModel.new(content)!
	found := model.project.completions(model.id, model.file, offset, 128)!
	mut names := []string{}
	for name in found.candidates.iter() {
		names << name.name
	}
	assert names == expected, marked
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
		'fn f(value int) { \$if debug { use(|) } }',
		'fn f(value int) { asm amd64 { | } }',
		'import va|lue\nfn f(value int) {}',
		'fn f[T](value T) { use(T|) }',
		'fn f(value int) { use(items.map(|)) }',
	]
	for source in sources {
		completion_case(source, [])!
	}
	completion_case("fn f(value int) { use('\${va|}') }", ['value'])!
}

fn test_completion_bounds_results_and_rejects_foreign_snapshots() {
	model := LocalModel.new('fn f(alpha int, beta int) { use() }')!
	offset := model.file.text.content.index(') }')?
	limited := model.project.completions(model.id, model.file, offset, 1)!
	assert limited.candidates.len() == 1
	assert limited.candidates[0].name == 'alpha'
	assert limited.incomplete
	exact := model.project.completions(model.id, model.file, offset, 2)!
	assert exact.candidates.len() == 2
	assert !exact.incomplete
	other := LocalModel.new(model.file.text.content)!
	if _ := model.project.completions(model.id, other.file, offset, 128) {
		assert false
	}
	for point in [-1, model.file.text.content.len + 1] {
		if _ := model.project.completions(model.id, model.file, point, 128) {
			assert false
		}
	}
	if _ := model.project.completions(model.id, model.file, offset, 0) {
		assert false
	}
}

fn test_completion_applied_candidates_keep_the_nearest_binding() {
	content := 'fn f(alpha int, beta int) {\n' +
		'{ alpha := 1\nuse() }\n}'
	model := LocalModel.new(content)!
	offset := content.index(') }')?
	found := model.project.completions(model.id, model.file, offset, 128)!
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
