module hir

import modules.ast { Children, Function }
import modules.lexer { Lexed }
import modules.parser { EntryPoint, Parse }

fn callable_refs(source string, entry EntryPoint) TypeRefs {
	parsed := entry.parse(Lexed.new(source)) or { panic(err) }
	for node in parsed.tree.walk() {
		function := Function.cast(node) or { continue }
		return TypeRefs.lower(function)
	}
	panic('missing callable: ${source}')
}

fn callable_operands(refs TypeRefs) []TypeOperand {
	mut operands := []TypeOperand{}
	for operand in refs.operands(refs.root()) {
		operands << operand
	}
	return operands
}

fn test_callable_signature_distinguishes_receiver_parameters_and_result() {
	source := 'fn (mut box Box[T]) apply[T](x, y int, rest ...T) ![]T {' +
		' hidden := fn(value BodyOnly) Other { return Other{} } }'
	refs := callable_refs(source, .file)
	operands := callable_operands(refs)
	expected := [
		TypeRole.receiver_type,
		.parameter_type,
		.parameter_type,
		.parameter_type,
		.return_type,
	]
	assert refs.get(refs.root()).kind == .function
	assert operands.map(it.role) == expected
	assert operands[1].typ == operands[2].typ
	assert refs.get(operands[1].typ).text == 'int'
	assert refs.get(operands[3].typ).kind == .variadic
	assert refs.get(operands[4].typ).kind == .fallible
	assert refs.nodes.filter(it.kind == .named).map(it.text) == [
		'Box',
		'T',
		'int',
		'T',
		'T',
	]
	receiver := refs.get(operands[0].typ)
	assert receiver.kind == .modified && receiver.text == 'mut'
	root := refs.origin(refs.root())
	assert source[root.start..root.end].trim_space().ends_with('![]T')
}

fn test_callable_forms_share_the_function_type_lowering() {
	cases := {
		'fn f(value int) !string {}':               EntryPoint.file
		'fn C.f(value int) !string':                .file
		'fn JS.f(value int) !string':               .file
		'interface I { apply(value int) !string }': .file
		'fn(value int) !string { return "" }':      .expression
		'fn(value int) !string':                    .type_expression
	}
	baseline := callable_refs('fn(int) !string', .type_expression)
	for source, entry in cases {
		refs := callable_refs(source, entry)
		assert refs.nodes == baseline.nodes, source
		assert refs.edges == baseline.edges, source
	}
}

fn test_grouped_mutable_parameters_share_one_type_subgraph() {
	source := 'fn f(mut a, b map[string][]Item, tail bool) {}'
	refs := callable_refs(source, .file)
	operands := callable_operands(refs)
	assert operands.len == 3
	assert operands[0].typ == operands[1].typ
	assert refs.get(operands[0].typ).text == 'mut'
	assert refs.get(operands[2].typ).text == 'bool'
	assert refs.nodes.len == 7
	assert refs.nodes.filter(it.kind == .modified).len == 1
	plain := callable_refs(source.replace('mut ', ''), .file)
	assert plain.nodes.all(it.kind != .modified)
	typed := callable_refs('fn(a int, b int, fn(x bool))', .type_expression)
	assert callable_operands(typed).len == 3
	expected := ['int', 'int', 'bool']
	assert typed.nodes.filter(it.kind == .named).map(it.text) == expected
}

fn test_callable_recovery_keeps_unknown_slots_and_punctuation_separate() {
	missing := callable_refs('fn f(x, y', .file)
	operands := callable_operands(missing)
	expected := [TypeRole.parameter_type, .parameter_type, .recovery]
	assert operands.map(it.role) == expected
	assert operands[0].typ == operands[1].typ
	assert missing.get(operands[0].typ).kind == .unknown
	assert missing.get(operands[2].typ).kind == .unknown
	for source in ['fn f()', 'fn f() {}', 'fn f() { broken('] {
		refs := callable_refs(source, .file)
		assert callable_operands(refs).len == 0
		assert refs.nodes.len == 1
	}
	unfinished := callable_refs('fn f(value int', .file)
	roles := callable_operands(unfinished).map(it.role)
	assert roles == [TypeRole.parameter_type, .recovery]
	assert unfinished.nodes.filter(it.kind == .named).map(it.text) == ['int']
}

fn test_callable_body_and_parameter_names_do_not_change_type_facts() {
	source := 'fn f[T](left, right T) (T, bool) { return left, true }'
	replaced := source.replace('left', 'first').replace('right', 'second')
	changed := replaced.replace('return first, true', 'broken := fn(')
	before := callable_refs(source, .file)
	after := callable_refs(changed, .file)
	assert before.nodes == after.nodes
	assert before.edges == after.edges
	assert before.origins != after.origins
	same_header := callable_refs(source.replace('return left, true', ''), .file)
	assert same_header == before
	operands := callable_operands(before)
	assert before.get(operands.last().typ).kind == .parenthesized
	assert operands.last().role == .return_type
}

fn test_callable_deep_grouped_parameters_have_linear_storage() {
	depth := 10000
	deep := 'fn(value '.repeat(depth) + 'T' + ')'.repeat(depth)
	refs := callable_refs('fn f(left, right ' + deep + ') {}', .file)
	assert refs.nodes.len == depth + 2
	assert refs.edges.len == depth + 2
	assert refs.nodes.filter(it.kind == .named).map(it.text) == ['T']
	for slot, node in refs.nodes {
		for edge in refs.edges[node.start..node.end] {
			assert edge.typ.index < slot
		}
	}
}

fn test_function_and_type_views_lower_to_identical_references() {
	parsed := Parse.type_expression(Lexed.new('fn(mut x, y []int) !bool'))!
	mut types := Children.new[ast.TypeRef](parsed.tree.root())
	typ := types.next()?
	function := Function.cast(typ.syntax)?
	assert TypeRefs.lower(function) == TypeRefs.lower(typ)
}

fn test_wide_grouped_signature_has_one_type_and_one_edge_per_slot() {
	count := 10000
	mut names := []string{cap: count}
	for slot in 0 .. count {
		names << 'value${slot}'
	}
	source := 'fn f(' + names.join(', ') + ' []int) {}'
	refs := callable_refs(source, .file)
	operands := callable_operands(refs)
	assert operands.len == count
	assert refs.nodes.len == 3
	assert refs.edges.len == count + 1
	assert operands.all(it == operands[0])
	assert refs.get(operands[0].typ).kind == .array
	span := refs.origin(operands[0].typ)
	assert source[span.start..span.end] == '[]int'
}

fn test_static_owner_is_a_type_reference_and_not_an_instance_parameter() {
	content := 'fn Store.make(value int) Store {}'
	parsed := Parse.file(Lexed.new(content))!
	mut nodes := parsed.tree.root().children()
	function := ast.Function.cast(nodes.node()?)?
	refs := TypeRefs.lower(function)
	mut roles := []TypeRole{}
	for operand in refs.operands(refs.root()) {
		roles << operand.role
	}
	expected := [TypeRole.owner_type, .parameter_type, .return_type]
	assert roles == expected
	name := refs.name_at(content.index('Store.make')?)?
	assert refs.get(name.reference).text == 'Store'
	assert name.selection.end - name.selection.start == 5
}
