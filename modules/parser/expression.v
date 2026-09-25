module parser

import modules.syntax
import modules.lexer

fn (mut p Parser) expression(task Task) {
	marker := p.start()
	p.tasks << Task{ ...task, step: .tail }
	if p.declaration_start() && p.current() != .kw_type {
		p.report(.expected_expression, .eof)
		p.complete(marker, .missing)
		return
	}
	current := p.current()
	prefix := match current {
		.plus, .minus, .star, .power { true }
		.logical_and, .bang, .bit_not { true }
		else { false }
	}
	launch := current in [.kw_spawn, .kw_go]
	address := current in [.ampersand, .arrow]
	if !address && !prefix && !launch {
		p.primary(marker, task.context)
		return
	}
	power := match current {
		.ampersand, .arrow { Power.address }
		.kw_spawn, .kw_go { Power.lowest }
		else { Power.prefix }
	}
	p.bump()
	kind := match current {
		.kw_spawn, .kw_go { syntax.Kind.launch_expression }
		else { syntax.Kind.prefix_expression }
	}
	finish := Task{ step: .complete, marker: marker, kind: kind }
	p.tasks << finish
	p.tasks << Task{ ...task, power: power }
}

fn (mut p Parser) primary(marker int, context Context) {
	if p.contextual_call() || p.current() == .kw_type {
		p.bump()
		p.complete(marker, .name)
		return
	}
	if p.token_word(p.cursor, 'sql') && p.peek() == .identifier {
		p.sql_start(marker)
		return
	}
	if context == .pattern && p.definite_type() {
		p.tasks << Task{ step: .complete, marker: marker, kind: .type_expression }
		p.tasks << Task{ step: .type_expression }
		return
	}
	if p.current() == .identifier {
		container := p.type_head()
		mapping := container == .map_type && p.peek() == .left_bracket
		channel := container == .channel_type && p.peek() != .left_paren
		if mapping || channel {
			p.type_value(marker)
			return
		}
	}
	current := p.current()
	match current {
		.kw_asm { p.assembly(marker) }
		.left_bracket { p.array_expression(marker) }
		.left_brace { p.braced_expression(marker) }
		.question { p.type_value(marker) }
		.dollar { p.comptime_start(Task{ marker: marker }) }
		.kw_struct, .kw_union { p.anonymous_value(marker) }
		.kw_if { p.if_expression(marker) }
		.kw_lock, .kw_rlock { p.lock_expression(marker) }
		.kw_select { p.select_expression(marker) }
		.pipe, .logical_or { p.lambda_expression(marker) }
		.kw_sizeof, .kw_typeof, .kw_isreftype, .kw_offsetof,
		.kw_dump, .kw_likely, .kw_unlikely {
			p.builtin_expression(marker)
		}
		else {
			p.atom(marker)
		}
	}
}

fn (mut p Parser) atom(marker int) {
	current := p.current()
	kind := match current {
		.identifier, .kw_shared { syntax.Kind.name }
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
	if kind == .match_expression && p.current() == .kw_mut {
		p.bump()
	}
	step := match kind {
		.match_expression { Step.match_body }
		.group_expression { Step.parentheses_end }
		.string_expression { Step.string_parts }
		else { Step.complete }
	}
	if step != .complete || kind == .unsafe_expression {
		p.tasks << Task{ step: step, marker: marker, kind: kind }
	}
	context := if step == .match_body { Context.head } else { Context.nested }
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
	if task.context == .field && p.current().is_keyword() && p.peek() == .colon {
		return
	}
	if task.context == .field && p.line_break && p.current() == .dot {
		name := p.significant_after(p.cursor)
		next := p.significant_after(name)
		if p.input.kinds[next] == .colon {
			return
		}
	}
	if task.context == .sql && p.sql_operator(task) {
		return
	}
	current := p.current()
	mut continued := match current {
		.kw_or, .dot, .logical_and, .logical_or, .pipe { true }
		.less, .less_equal, .greater, .greater_equal { true }
		.equal, .not_equal { true }
		else { false }
	}
	if current == .left_paren && p.events[p.last].kind == .name {
		first := p.significant_after(p.cursor)
		next := p.significant_after(first)
		continued = p.input.kinds[next] == .colon
	}
	if task.context !in [.nested, .sql] && p.line_break && !continued {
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
		.arrow { Task{ step: .expression, kind: .send_expression } }
		.kw_is { Task{ step: .type_expression, kind: .type_test_expression } }
		.kw_as { Task{ step: .type_expression, kind: .cast_expression } }
		else { Task{ step: .expression, kind: .binary_expression } }
	}
	finish := Task{ step: .complete, marker: marker, kind: operation.kind }
	operand := Task{ ...task, step: operation.step, power: binding.right }
	p.tasks << Task{ ...task, step: .tail }
	p.tasks << finish
	if operator == .kw_in {
		p.tasks << Task{ ...task, step: .in_range }
	}
	p.tasks << operand
}

fn (mut p Parser) postfix(task Task) {
	kind := p.current()
	if kind == .kw_or && u8(task.power) > u8(Power.handler) {
		return
	}
	if kind == .left_brace {
		if task.context in [.head, .iterator, .pattern] && !p.constructor_head() {
			return
		}
		previous := p.events[p.last].kind
		if previous !in [.name, .member_expression, .bracket_application] {
			return
		}
		p.tasks << Task{ ...task, step: .tail }
		p.construction(p.precede(), .struct_expression)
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
	if p.current() == .dollar {
		p.bump()
		finish := Task{
			step:   .parentheses_end
			marker: marker
			kind:   .comptime_member
		}
		if p.current() == .left_paren {
			p.bump()
			p.tasks << finish
			p.tasks << Task{ step: .expression }
			return
		}
		p.expect(.identifier)
		p.complete(marker, .comptime_member)
		return
	}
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
	p.tasks << Task{ step: .expression, context: .head }
}

fn (mut p Parser) in_range(task Task) {
	if p.current() != .range || p.line_break {
		return
	}
	marker := p.precede()
	p.bump()
	p.tasks << Task{ step: .complete, marker: marker, kind: .range_expression }
	p.tasks << Task{ ...task, step: .expression, power: .sum }
}
