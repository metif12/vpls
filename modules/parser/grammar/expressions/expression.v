module parser

import modules.lexer
import modules.syntax { Completed, Marker }

@[flag]
enum ExprRules as u8 {
	line_sensitive
	control_head
	stop_in
	pattern
	fields
	sql
}

const line_expr = Expression{ rules: .line_sensitive }

const head_expr = Expression{ rules: line_expr.rules | .control_head }

const iterator_expr = Expression{ rules: head_expr.rules | .stop_in }

const pattern_expr = Expression{ rules: head_expr.rules | .pattern }

const field_expr = Expression{ rules: line_expr.rules | .fields }

const sql_expr = Expression{ rules: .sql }

struct Expression {
	power Power
	rules ExprRules
}

fn (expr Expression) resume(mut p Parser) Dispatch {
	p.pending << ExpressionTail(expr)
	marker := p.builder.start()
	if p.declaration_start() && p.current() != .kw_type {
		p.report(.expected_expression, .eof)
		return p.complete(marker, .missing)
	}
	current := p.current()
	power := match current {
		.plus, .minus, .star, .power { Power.prefix }
		.logical_and, .bang, .bit_not { Power.prefix }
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
	return p.wrap(Node{marker, kind}, operand)
}

fn Expression.primary_rules() [256]Rule[Marker] {
	mut rules := [256]Rule[Marker]{}
	for i in 0 .. rules.len { rules[i] = Parser.atom }
	rules[int(lexer.Kind.kw_mut)] = Parser.mutable_guard
	rules[int(lexer.Kind.kw_asm)] = Parser.assembly
	rules[int(lexer.Kind.left_brace)] = Parser.braced_expression
	rules[int(lexer.Kind.question)] = Parser.type_value
	rules[int(lexer.Kind.kw_struct)] = Parser.anonymous_value
	rules[int(lexer.Kind.kw_union)] = Parser.anonymous_value
	rules[int(lexer.Kind.kw_if)] = Parser.if_expression
	rules[int(lexer.Kind.kw_match)] = Parser.match_expression
	rules[int(lexer.Kind.kw_lock)] = Parser.lock_expression
	rules[int(lexer.Kind.kw_rlock)] = Parser.lock_expression
	rules[int(lexer.Kind.kw_select)] = Parser.select_expression
	rules[int(lexer.Kind.pipe)] = Parser.lambda_expression
	rules[int(lexer.Kind.logical_or)] = Parser.lambda_expression
	rules[int(lexer.Kind.kw_sizeof)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_typeof)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_isreftype)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_offsetof)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_dump)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_likely)] = Parser.builtin_expression
	rules[int(lexer.Kind.kw_unlikely)] = Parser.builtin_expression
	rules[int(lexer.Kind.left_paren)] = Parser.group
	return rules
}

fn (mut p Parser) primary(marker Marker, rules ExprRules) Dispatch {
	if p.contextual_call() || p.current() == .kw_type {
		p.bump()
		return p.complete(marker, .name)
	}
	if p.word(p.cursor) == 'sql' && p.peek() == .identifier {
		return p.sql_start(marker)
	}
	if rules.has(.pattern) && p.definite_type() {
		return p.wrap(Node{marker, .type_expression}, TypeMode.normal)
	}
	if p.current() == .identifier {
		container := p.type_head()
		mapping := container == .map_type && p.peek() == .left_bracket
		channel := container == .channel_type && p.peek() != .left_paren
		if mapping || channel {
			return p.type_value(marker)
		}
	}
	if p.current() == .dollar {
		return p.comptime_start(Scoped{marker, Scope{}})
	}
	return primary_rules[int(p.current())](mut p, marker)
}

const primary_rules = Expression.primary_rules()

fn (mut p Parser) mutable_guard(marker Marker) Dispatch {
	if p.peek() != .identifier { return p.atom(marker) }
	operator := p.significant_after(p.next)
	if p.input.kinds[operator] != .kw_is { return p.atom(marker) }
	p.bump()
	return p.wrap(Node{marker, .guard_binding}, Expression{ power: .prefix })
}

fn (mut p Parser) atom(marker Marker) Dispatch {
	kind := match p.current() {
		.identifier, .kw_shared, .kw_module { syntax.Kind.name }
		.number, .character, .raw_string { syntax.Kind.literal }
		.kw_true, .kw_false, .kw_none, .kw_nil { syntax.Kind.literal }
		.left_bracket { syntax.Kind.array_initializer }
		.string_start { syntax.Kind.string_expression }
		.kw_unsafe { syntax.Kind.unsafe_expression }
		.kw_fn { syntax.Kind.function_expression }
		.dot { syntax.Kind.member_expression }
		else { return p.operand_error(marker, .expected_expression) }
	}
	p.bump()
	return match kind {
		.member_expression { p.member(marker) }
		.function_expression { p.function_expression(marker) }
		.array_initializer { Sequence{ marker: marker, kind: kind } }
		.unsafe_expression { p.block_finish(Node{marker, kind}) }
		.string_expression { p.string_parts(marker) }
		else { p.complete(marker, kind) }
	}
}

fn (mut p Parser) group(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .group_expression}
	return p.then(Expression{}, node, Parser.delimiter_end)
}

fn (tail ExpressionTail) resume(mut p Parser) Dispatch {
	expr := Expression(tail)
	left := p.completed()
	rules := expr.rules
	if rules.has(.fields) && p.field_boundary() {
		return p.emit(left)
	}
	current := p.current()
	if rules.has(.sql) && p.sql_operation(expr) {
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
	if current == .left_paren && p.builder.kind(left) == .name {
		first := p.significant_after(p.cursor)
		next := p.significant_after(first)
		continued = p.input.kinds[next] == .colon
	}
	if p.line_break && current == .kw_or && p.peek() == .assign {
		return p.emit(left)
	}
	if rules.has(.line_sensitive) && p.line_break && !continued {
		return p.emit(left)
	}
	if rules.has(.stop_in) && current == .kw_in {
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
	marker := p.builder.precede(left)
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
	p.pending << ExpressionTail(expr)
	p.pending << node
	if operator in [.kw_is, .kw_as] { return TypeMode.normal }
	operand := Expression{binding.right, rules}
	if operator == .kw_in {
		p.pending << RangeTail{Expression{Power.sum, rules}, .comparison}
	}
	return operand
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
		if expr.rules.has(.control_head) && !p.constructor_head(p.cursor) {
			return p.emit(left)
		}
		previous := p.builder.kind(left)
		if previous !in [.name, .member_expression, .bracket_application] {
			return p.emit(left)
		}
		node := Node{p.builder.precede(left), .struct_expression}
		p.pending << ExpressionTail(expr)
		return p.construction(node)
	}
	match kind {
		.left_paren, .left_bracket, .gated_left_bracket {}
		.dot, .question, .bang, .increment, .decrement {}
		.kw_or {}
		else { return p.emit(left) }
	}
	marker := p.builder.precede(left)
	p.bump()
	p.pending << ExpressionTail(expr)
	return match kind {
		.dot { p.member(marker) }
		.left_paren { Sequence{ marker: marker, kind: .call_expression } }
		.left_bracket, .gated_left_bracket { p.index_start(marker) }
		.kw_or { p.block_finish(Node{marker, .or_expression}) }
		else { p.complete(marker, .postfix_expression) }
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
	if comptime && p.take(.left_paren) {
		selector := Expression{}
		return p.then(selector, node, Parser.delimiter_end)
	}
	if comptime {
		name := p.builder.start()
		p.expect(.identifier)
		p.builder.complete(name, .name)
		return node.resume(mut p)
	}
	p.expect_word()
	return node.resume(mut p)
}

enum RangeMode {
	comparison
	iterator
	pattern
}

struct RangeTail {
	operand Expression
	mode    RangeMode
}

fn (tail RangeTail) resume(mut p Parser) Dispatch {
	kind := p.current()
	ellipsis := kind == .ellipsis && tail.mode != .comparison
	if p.line_break || (kind != .range && !ellipsis) { return p.advance() }
	expected := if tail.mode == .pattern { lexer.Kind.ellipsis } else { .range }
	if kind != expected { p.report(.unexpected_token, expected) }
	marker := p.builder.precede(p.completed())
	p.bump()
	return p.wrap(Node{marker, .range_expression}, tail.operand)
}
