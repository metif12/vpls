module parser

import modules.syntax
import modules.lexer

enum Power as u8 {
	lowest
	logical_or
	logical_and
	comparison
	sum
	product
	power
	prefix
	handler
	address
	postfix
}

struct Binding {
	left  Power
	right Power
}

fn (mut p Parser) expression(task Task) {
	marker := p.start()
	p.tasks << Task{ ...task, step: .tail }
	if p.declaration_start() {
		p.report(.expected_expression, .eof)
		p.complete(marker, .missing)
		return
	}
	current := p.current()
	if current == .kw_if {
		p.if_expression(marker)
		return
	}
	if current == .kw_match {
		p.bump()
		p.tasks << Task{ step: .match_body, marker: marker }
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	kind := match current {
		.identifier { syntax.Kind.name }
		.number, .character, .raw_string { syntax.Kind.literal }
		.kw_true, .kw_false, .kw_none, .kw_nil { syntax.Kind.literal }
		.minus, .ampersand, .star { syntax.Kind.prefix_expression }
		.logical_and, .bang, .bit_not, .arrow { syntax.Kind.prefix_expression }
		.left_paren { syntax.Kind.group_expression }
		.string_start { syntax.Kind.string_expression }
		.kw_unsafe { syntax.Kind.unsafe_expression }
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
	if kind in [.name, .literal, .error] {
		p.complete(marker, kind)
		return
	}
	if kind == .member_expression {
		p.member(marker)
		return
	}
	step := match kind {
		.group_expression { Step.group_end }
		.string_expression { Step.string_parts }
		else { Step.complete }
	}
	p.tasks << Task{ step: step, marker: marker, kind: kind }
	if kind == .group_expression {
		p.tasks << Task{ step: .expression }
		return
	}
	if kind == .unsafe_expression {
		p.block()
		return
	}
	if kind != .prefix_expression {
		return
	}
	power := match current {
		.ampersand { Power.address }
		else { Power.prefix }
	}
	p.tasks << Task{ ...task, power: power }
}

fn (mut p Parser) tail(task Task) {
	current := p.current()
	if task.context != .nested && p.line_break && current != .kw_or {
		return
	}
	if task.context == .iterator && current == .kw_in {
		return
	}
	binding := p.binary_binding() or {
		p.postfix(task)
		return
	}
	if u8(binding.left) < u8(task.power) {
		return
	}
	marker := p.precede()
	operator := match current {
		.bang { p.input.kinds[p.cursor + 1] }
		else { current }
	}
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

fn (p &Parser) binary_binding() ?Binding {
	kind := p.current()
	operator := match kind {
		.bang { p.input.kinds[p.cursor + 1] }
		else { kind }
	}
	if kind == .bang && operator !in [.kw_in, .kw_is] {
		return none
	}
	comparison := Binding{.comparison, .sum}
	product := Binding{.product, .power}
	return match operator {
		.logical_or { Binding{.logical_or, .logical_and} }
		.logical_and { Binding{.logical_and, .comparison} }
		.equal, .not_equal { comparison }
		.less, .less_equal, .greater, .greater_equal { comparison }
		.kw_in, .kw_is { comparison }
		.plus, .minus, .pipe, .caret { Binding{.sum, .product} }
		.star, .slash, .percent, .ampersand { product }
		.left_shift, .right_shift, .unsigned_shift { product }
		.power { Binding{.power, .power} }
		.kw_as { Binding{.postfix, .postfix} }
		else { none }
	}
}
