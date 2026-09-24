module parser

import modules.syntax
import modules.lexer

fn (mut p Parser) expression(task Task) {
	marker := p.start()
	p.tasks << Task{ ...task, step: .tail }
	if p.declaration_start() {
		p.report(.expected_expression, .eof)
		p.complete(marker, .missing)
		return
	}
	current := p.current()
	prefix := current in [.minus, .star, .logical_and, .bang, .bit_not, .arrow]
	if current != .ampersand && !prefix {
		p.primary(marker)
		return
	}
	power := if current == .ampersand { Power.address } else { Power.prefix }
	p.bump()
	finish := Task{ step: .complete, marker: marker, kind: .prefix_expression }
	p.tasks << finish
	p.tasks << Task{ ...task, power: power }
}

fn (mut p Parser) primary(marker int) {
	current := p.current()
	if current == .kw_if {
		p.if_expression(marker)
		return
	}
	kind := match current {
		.identifier { syntax.Kind.name }
		.number, .character, .raw_string { syntax.Kind.literal }
		.kw_true, .kw_false, .kw_none, .kw_nil { syntax.Kind.literal }
		.left_paren { syntax.Kind.group_expression }
		.string_start { syntax.Kind.string_expression }
		.kw_unsafe { syntax.Kind.unsafe_expression }
		.kw_fn { syntax.Kind.function_expression }
		.kw_match { syntax.Kind.match_expression }
		.dot { syntax.Kind.member_expression }
		.eof, .right_paren, .right_bracket, .right_brace { syntax.Kind.missing }
		.left_brace, .kw_else, .kw_or { syntax.Kind.missing }
		.interpolation_end, .string_end { syntax.Kind.missing }
		.comma, .semicolon, .colon, .range { syntax.Kind.missing }
		else { syntax.Kind.error }
	}
	if kind in [.missing, .error] {
		p.report(.expected_expression, .eof)
	}
	if kind == .missing {
		p.complete(marker, kind)
		return
	}
	p.bump()
	step := match kind {
		.match_expression { Step.match_body }
		.group_expression { Step.group_end }
		.string_expression { Step.string_parts }
		else { Step.complete }
	}
	if step != .complete || kind == .unsafe_expression {
		p.tasks << Task{ step: step, marker: marker, kind: kind }
	}
	context := if step == .match_body { Context.line } else { Context.nested }
	operand := Task{ step: .expression, context: context }
	match kind {
		.member_expression { p.member(marker) }
		.function_expression { p.function_expression(marker) }
		.match_expression, .group_expression { p.tasks << operand }
		.unsafe_expression { p.block() }
		.string_expression {}
		else { p.complete(marker, kind) }
	}
}

fn (mut p Parser) tail(task Task) {
	current := p.current()
	if task.context != .nested && p.line_break && current != .kw_or {
		return
	}
	if task.context == .iterator && current == .kw_in {
		return
	}
	mut operator := current
	if current == .bang {
		next := p.input.kinds[p.cursor + 1]
		operator = if next in [.kw_in, .kw_is] { next } else { current }
	}
	binding := Binding.infix(operator) or {
		p.postfix(task)
		return
	}
	if u8(binding.left) < u8(task.power) {
		return
	}
	marker := p.precede()
	p.bump()
	if current == .bang {
		p.bump()
	}
	operation := match operator {
		.kw_is { Task{ step: .type_expression, kind: .type_test_expression } }
		.kw_as { Task{ step: .type_expression, kind: .cast_expression } }
		else { Task{ step: .expression, kind: .binary_expression } }
	}
	finish := Task{ step: .complete, marker: marker, kind: operation.kind }
	operand := Task{ ...task, step: operation.step, power: binding.right }
	p.tasks << Task{ ...task, step: .tail }
	p.tasks << finish
	p.tasks << operand
}

fn (mut p Parser) postfix(task Task) {
	kind := p.current()
	if kind == .kw_or && u8(task.power) > u8(Power.handler) {
		return
	}
	match kind {
		.left_paren, .left_bracket, .gated_left_bracket {}
		.dot, .question, .bang, .increment, .decrement {}
		.kw_or {}
		else { return }
	}
	marker := p.precede()
	p.bump()
	p.tasks << Task{ ...task, step: .tail }
	if kind == .dot {
		p.member(marker)
		return
	}
	if kind in [.left_paren, .left_bracket, .gated_left_bracket] {
		call := kind == .left_paren
		step := if call { Step.arguments } else { Step.index_start }
		p.tasks << Task{ step: step, marker: marker }
		return
	}
	if kind != .kw_or {
		p.complete(marker, .postfix_expression)
		return
	}
	finish := Task{ step: .complete, marker: marker, kind: .or_expression }
	p.tasks << finish
	p.block()
}

fn (mut p Parser) member(marker int) {
	if p.current().is_keyword() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.complete(marker, .member_expression)
}

fn (mut p Parser) range_expression(expected lexer.Kind) {
	kind := p.current()
	if p.line_break || kind !in [.range, .ellipsis] {
		return
	}
	if kind != expected {
		p.report(.unexpected_token, expected)
	}
	marker := p.precede()
	p.bump()
	p.tasks << Task{ step: .complete, marker: marker, kind: .range_expression }
	p.tasks << Task{ step: .expression, context: .line }
}
