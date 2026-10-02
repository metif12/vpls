module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_select_arm_views_distinguish_receive_bindings_from_other_headers() {
	content := 'select {\n' +
		'value := <-input { use(value) }\n' +
		'value = <-input { use(value) }\n' +
		'output <- value { done() }\n' +
		'delay { expired() }\nelse { idle() } }'
	parsed := Parse.expression(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut heads := []string{}
	mut bindings := []string{}
	for node in parsed.tree.walk() {
		arm := SelectArm.cast(node) or { continue }
		mut head := arm.head
		heads << if first := head.node() { first.text() } else { '' }
		name := if binding := arm.binding { binding.token.text() } else { '' }
		bindings << name
		assert arm.body.kind == .block
	}
	expected := [
		'<-input',
		'value = <-input',
		'output <- value',
		'delay',
		'',
	]
	assert heads.map(it.trim_space()) == expected
	assert bindings == ['value', '', '', '', '']
}

fn test_select_receive_refinement_rejects_invalid_declaration_shapes() {
	cases := [
		'value := 1',
		'value := (<-input)',
		'value := <-input or { 0 }',
		'object.field := <-input',
		'values[0] := <-input',
		'value := <-;',
	]
	for header in cases {
		parsed := Parse.expression(Lexed.new('select { ${header} {} }'))!
		assert_no_receive_binding(parsed)
	}
}

fn assert_no_receive_binding(parsed &Parse) {
	for node in parsed.tree.walk() {
		arm := SelectArm.cast(node) or { continue }
		assert arm.binding == none
	}
}

fn test_assembly_operand_views_ignore_selectors_aliases_and_templates() {
	content := 'asm amd64 {\n mov result, input\n' +
		'; "=r" (result) as output\n' +
		'; [named] "r" (values[index + 1]) as input\n' +
		'; memory\n; done\n}'
	parsed := Parse.expression(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut expressions := []string{}
	for node in parsed.tree.walk() {
		operand := AssemblyOperand.cast(node) or { continue }
		expressions << operand.syntax.text().trim_space()
	}
	assert expressions == ['result', 'values[index + 1]']
}

fn test_assembly_constraints_without_host_parentheses_have_no_view() {
	parsed := Parse.expression(Lexed.new('asm amd64 { ; =r result\n }'))!
	for node in parsed.tree.walk() {
		assert AssemblyOperand.cast(node) == none
	}
}
