module hir

import modules.ast { Children, Function }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }

fn callable_refs(source string, entry EntryPoint) HeaderRefs {
	parsed := entry.parse(Lexed.new(source)) or { panic(err) }
	for node in parsed.tree.walk() {
		function := Function.cast(node) or { continue }
		return HeaderRefs.lower(function)
	}
	panic('missing callable: ${source}')
}

fn test_callable_signature_excludes_body_and_grouped_parameter_names() {
	source := 'fn (mut box Box[T]) apply[T](x, y int, rest ...T) ![]T {' +
		' hidden := fn(value BodyOnly) Other { return Other{} } }'
	refs := callable_refs(source, .file)
	assert refs.sites.map(it.id) == ['Box', 'T', 'int', 'T', 'T']
	for slot, site in refs.sites {
		span := site.selection
		assert source[span.start..span.end] == refs.sites[slot].id
	}
}

fn test_callable_forms_share_type_names() {
	cases := {
		'fn f(value int) !string {}':               EntryPoint.file
		'fn C.f(value int) !string':                .file
		'fn JS.f(value int) !string':               .file
		'interface I { apply(value int) !string }': .file
		'fn(value int) !string { return "" }':      .expression
		'fn(value int) !string':                    .type_expression
	}
	for source, entry in cases {
		refs := callable_refs(source, entry)
		assert refs.sites.map(it.id) == ['int', 'string']
	}
}

fn test_grouped_parameters_record_each_type_occurrence_once() {
	source := 'fn f(mut a, b map[string][]Item, tail bool) {}'
	refs := callable_refs(source, .file)
	assert refs.sites.map(it.id) == ['string', 'Item', 'bool']
	plain := callable_refs(source.replace('mut ', ''), .file)
	assert refs.sites.map(it.id) == plain.sites.map(it.id)
	typed := callable_refs('fn(a int, b int, fn(x bool))', .type_expression)
	assert typed.sites.map(it.id) == ['int', 'int', 'bool']
}

fn test_callable_recovery_does_not_invent_type_names() {
	for source in ['fn f(x, y', 'fn f()', 'fn f() {}', 'fn f() { broken('] {
		assert callable_refs(source, .file).sites.len == 0
	}
	unfinished := callable_refs('fn f(value int', .file)
	assert unfinished.sites.map(it.id) == ['int']
}

fn test_callable_body_and_parameter_names_do_not_change_type_facts() {
	source := 'fn f[T](left, right T) (T, bool) { return left, true }'
	replaced := source.replace('left', 'first').replace('right', 'second')
	changed := replaced.replace('return first, true', 'broken := fn(')
	before := callable_refs(source, .file)
	after := callable_refs(changed, .file)
	assert before.sites.map(it.id) == after.sites.map(it.id)
	assert before.sites.map(it.selection) != after.sites.map(it.selection)
	same_header := callable_refs(source.replace('return left, true', ''), .file)
	assert same_header == before
}

fn test_callable_deep_grouped_parameters_have_bounded_name_storage() {
	depth := 10000
	deep := 'fn(value '.repeat(depth) + 'T' + ')'.repeat(depth)
	refs := callable_refs('fn f(left, right ' + deep + ') {}', .file)
	assert refs.sites.map(it.id) == ['T']
}

fn test_function_and_type_views_lower_to_identical_references() {
	parsed := EntryPoint.type_expression.source('fn(mut x, y []int) !bool')!
	mut types := Children.new[ast.TypeRef](parsed.tree.root())
	typ := types.next()?
	function := Function.cast(typ.syntax)?
	assert HeaderRefs.lower(function) == HeaderRefs.lower(typ)
}

fn test_static_owner_is_a_type_name() {
	content := 'fn Store.make(value int) Store {}'
	refs := callable_refs(content, .file)
	assert refs.sites.map(it.id) == ['Store', 'int', 'Store']
	assert refs.sites[0].selection == Span{3, 8}
}
