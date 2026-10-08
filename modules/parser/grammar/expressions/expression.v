module parser

import modules.syntax { Completed, Marker }
import modules.lexer

struct Expression {
	power Power
	rules ExprRules
}

fn (mut p Parser) expression(expr Expression) Dispatch {
	p.listen(expr, Parser.tail)
	marker := p.events.start()
	if p.declaration_start() && p.current() != .kw_type {
		p.report(.expected_expression, .eof)
		return p.complete(marker, .missing)
	}
	current := p.current()
	power := match current {
		.plus, .minus, .star, .power,
		.logical_and, .bang, .bit_not {
			Power.prefix
		}
		.ampersand, .arrow { Power.address }
		.ellipsis { Power.lowest }
		.kw_spawn, .kw_go { Power.lowest }
		else { return p.primary(marker, expr.rules) }
	}
	p.bump()
	kind := match current {
		.kw_spawn, .kw_go { syntax.Kind.launch_expression }
		.ellipsis { syntax.Kind.update_expression }
		else { syntax.Kind.prefix_expression }
	}
	operand := Expression{power, expr.rules}
	node := Node{marker, kind}
	return p.call(operand, Parser.expression, node, Parser.finish)
}

fn (mut p Parser) primary(marker Marker, rules ExprRules) Dispatch {
	if p.contextual_call() || p.current() == .kw_type {
		p.bump()
		return p.complete(marker, .name)
	}
	if p.token_word(p.cursor, 'sql') && p.peek() == .identifier {
		return p.sql_start(marker)
	}
	if rules.pattern && p.definite_type() {
		node := Node{marker, .type_expression}
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
	}
	if p.current() == .identifier {
		container := p.type_head()
		mapping := container == .map_type && p.peek() == .left_bracket
		channel := container == .channel_type && p.peek() != .left_paren
		if mapping || channel {
			return p.type_value(marker)
		}
	}
	match p.current() {
		.kw_asm { return p.assembly(marker) }
		.left_bracket { return p.array_expression(marker) }
		.left_brace { return p.braced_expression(marker) }
		.question { return p.type_value(marker) }
		.dollar { return p.comptime_start(Scoped{marker, Scope{}}) }
		.kw_struct, .kw_union { return p.anonymous_value(marker) }
		.kw_if { return p.if_expression(marker) }
		.kw_match { return p.match_expression(marker) }
		.kw_lock, .kw_rlock { return p.lock_expression(marker) }
		.kw_select { return p.select_expression(marker) }
		.pipe, .logical_or { return p.lambda_expression(marker) }
		.kw_sizeof, .kw_typeof, .kw_isreftype, .kw_offsetof,
		.kw_dump, .kw_likely, .kw_unlikely {
			return p.builtin_expression(marker)
		}
		else { return p.atom(marker) }
	}
}

fn (mut p Parser) atom(marker Marker) Dispatch {
	current := p.current()
	kind := match current {
		.identifier, .kw_shared { syntax.Kind.name }
		.number, .character, .raw_string { syntax.Kind.literal }
		.kw_true, .kw_false, .kw_none, .kw_nil { syntax.Kind.literal }
		.left_paren { syntax.Kind.group_expression }
		.string_start { syntax.Kind.string_expression }
		.kw_unsafe { syntax.Kind.unsafe_expression }
		.kw_fn { syntax.Kind.function_expression }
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
		return p.complete(marker, kind)
	}
	p.bump()
	match kind {
		.member_expression { return p.member(marker) }
		.function_expression { return p.function_expression(marker) }
		.group_expression {
			node := Node{marker, kind}
			expr := Expression{}
			return p.call(expr, Parser.expression, node, Parser.parentheses_end)
		}
		.unsafe_expression {
			return p.then(Parser.block, Node{marker, kind}, Parser.finish)
		}
		.string_expression { return p.queue(marker, Parser.string_parts) }
		else { return p.complete(marker, kind) }
	}
}

fn (mut p Parser) tail(expr Expression, left Completed) Dispatch {
	rules := expr.rules
	if rules.fields && p.field_boundary() {
		return p.emit(left)
	}
	current := p.current()
	if rules.sql && p.sql_operation(expr) {
		return p.sql_operator(expr, left)
	}
	mut continued := match current {
		.kw_or, .dot, .logical_and, .logical_or, .pipe { true }
		.less, .less_equal, .greater, .greater_equal { true }
		.equal, .not_equal { true }
		.slash, .percent, .left_shift, .right_shift { true }
		.unsigned_shift, .caret { true }
		else { false }
	}
	if current == .left_paren && p.events.kind(left) == .name {
		first := p.significant_after(p.cursor)
		next := p.significant_after(first)
		continued = p.input.kinds[next] == .colon
	}
	if rules.lines == .statement && p.line_break && !continued {
		return p.emit(left)
	}
	if rules.stop_in && current == .kw_in {
		return p.emit(left)
	}
	mut operator := current
	if current == .bang {
		next := p.input.kinds[p.cursor + 1]
		operator = if next in [.kw_in, .kw_is] { next } else { current }
	}
	binding := Binding.infix(operator) or { return p.postfix(expr, left) }
	if u8(binding.left) < u8(expr.power) {
		return p.emit(left)
	}
	marker := p.events.precede(left)
	p.bump()
	if current == .bang {
		p.bump()
	}
	kind := match operator {
		.arrow { syntax.Kind.send_expression }
		.kw_is { syntax.Kind.type_test_expression }
		.kw_as { syntax.Kind.cast_expression }
		else { syntax.Kind.binary_expression }
	}
	node := Node{marker, kind}
	if operator in [.kw_is, .kw_as] {
		type_rule := Rule[TypeMode](Parser.parse_type)
		return p.wrapped(TypeMode.normal, type_rule, node, expr, Parser.tail)
	}
	operand := Expression{binding.right, rules}
	parse := match operator {
		.kw_in { Rule[Expression](Parser.membership_operand) }
		else { Rule[Expression](Parser.expression) }
	}
	return p.wrapped(operand, parse, node, expr, Parser.tail)
}

fn (mut p Parser) field_boundary() bool {
	if p.current().is_keyword() && p.peek() == .colon {
		return true
	}
	if !p.line_break || p.current() != .dot {
		return false
	}
	name := p.significant_after(p.cursor)
	next := p.significant_after(name)
	return p.input.kinds[next] == .colon
}

fn (mut p Parser) postfix(expr Expression, left Completed) Dispatch {
	kind := p.current()
	if kind == .kw_or && u8(expr.power) > u8(Power.handler) {
		return p.emit(left)
	}
	if kind == .left_brace {
		if expr.rules.braces == .control && !p.constructor_head() {
			return p.emit(left)
		}
		previous := p.events.kind(left)
		if previous !in [.name, .member_expression, .bracket_application] {
			return p.emit(left)
		}
		node := Node{p.events.precede(left), .struct_expression}
		return p.read(node, Parser.construction, expr, Parser.tail)
	}
	match kind {
		.left_paren, .left_bracket, .gated_left_bracket {}
		.dot, .question, .bang, .increment, .decrement {}
		.kw_or {}
		else { return p.emit(left) }
	}
	marker := p.events.precede(left)
	p.bump()
	match kind {
		.dot {
			return p.read(marker, Parser.member, expr, Parser.tail)
		}
		.left_paren {
			return p.read(marker, Parser.arguments, expr, Parser.tail)
		}
		.left_bracket, .gated_left_bracket {
			return p.read(marker, Parser.index_start, expr, Parser.tail)
		}
		.kw_or {
			node := Node{marker, .or_expression}
			return p.enclosed(Parser.block, node, expr, Parser.tail)
		}
		else {
			completed := p.events.complete(marker, .postfix_expression)
			return p.continue_with(expr, Parser.tail, completed)
		}
	}
}

fn (mut p Parser) member(marker Marker) Dispatch {
	comptime := p.current() == .dollar
	node := Node{
		marker: marker
		kind:   if comptime { .comptime_member } else { .member_expression }
	}
	if comptime {
		p.bump()
	}
	if comptime && p.current() == .left_paren {
		p.bump()
		selector := Expression{}
		return p.call(selector, Parser.expression, node, Parser.parentheses_end)
	}
	if comptime {
		name := p.events.start()
		p.expect(.identifier)
		p.events.complete(name, .name)
		return p.complete(node.marker, node.kind)
	}
	if p.current().is_keyword() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) range_tail(inclusive bool, left Completed) Dispatch {
	expected := if inclusive { lexer.Kind.ellipsis } else { lexer.Kind.range }
	kind := p.current()
	if p.line_break || kind !in [.range, .ellipsis] {
		return p.emit(left)
	}
	if kind != expected {
		p.report(.unexpected_token, expected)
	}
	marker := p.events.precede(left)
	p.bump()
	expr := Expression{ rules: head_expression }
	node := Node{marker, .range_expression}
	return p.call(expr, Parser.expression, node, Parser.finish)
}

fn (mut p Parser) membership_operand(expr Expression) Dispatch {
	return p.read(expr, Parser.expression, expr, Parser.in_range)
}

fn (mut p Parser) in_range(expr Expression, left Completed) Dispatch {
	if p.current() != .range || p.line_break {
		return p.emit(left)
	}
	marker := p.events.precede(left)
	p.bump()
	operand := Expression{Power.sum, expr.rules}
	node := Node{marker, .range_expression}
	return p.call(operand, Parser.expression, node, Parser.finish)
}
