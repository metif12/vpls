module parser

import modules.syntax { Marker, Kind }

struct Values {
	marker Marker @[required]
	rules  ExprRules
}

struct Statement {
	node      Node
	rules     ExprRules
	separated bool
}

fn (mut p Parser) statement_end(node Node) Dispatch {
	current := p.current()
	if current == .semicolon {
		p.bump()
		return p.complete(node.marker, node.kind)
	}
	boundary := current in [.eof, .right_brace, .right_paren, .kw_else]
	if p.line_break || boundary { return p.complete(node.marker, node.kind) }
	attributed := node.kind in [.local_declaration, .assignment_statement]
	if attributed && current == .attribute_start {
		return p.call(true, Parser.attributes, node, Parser.statement_close)
	}
	return p.statement_close(node)
}

fn (mut p Parser) statement_close(node Node) Dispatch {
	sequential := match node.kind {
		.local_declaration, .assignment_statement { true }
		.expression_statement, .return_statement, .assert_statement { true }
		else { false }
	}
	continued := match p.current() {
		.identifier, .kw_break, .kw_continue, .kw_return, .kw_goto { true }
		.kw_mut, .kw_static, .kw_shared, .kw_atomic, .kw_volatile { true }
		.kw_if, .kw_for, .kw_defer, .kw_assert, .kw_unsafe { true }
		else { false }
	}
	if !sequential || !continued { p.separator() }
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) block() Dispatch {
	marker := p.events.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(marker, .block)
	}
	p.bump()
	return p.queue(marker, Parser.block_items)
}

fn (mut p Parser) block_items(marker Marker) Dispatch {
	if p.block_boundary() {
		p.expect(.right_brace)
		return p.complete(marker, .block)
	}
	if p.current() == .semicolon {
		p.bump()
		return p.queue(marker, Parser.block_items)
	}
	p.repeat(Node{marker, .block}, Parser.block_next)
	return Dispatch{Parser.statement}
}

fn (mut p Parser) block_next(list Node, checkpoint Checkpoint) Dispatch {
	if !p.block_boundary() {
		p.progress(checkpoint)
	}
	return p.queue(list.marker, Parser.block_items)
}

fn (mut p Parser) statement() Dispatch {
	current := p.current()
	if current == .left_brace && !p.map_literal_start() {
		return p.block()
	}
	marker := p.events.start()
	local_type := current in [.kw_struct, .kw_union, .kw_enum, .kw_type]
	if local_type && p.peek() == .identifier {
		return p.file_declaration(marker)
	}
	if current == .dollar && p.peek() in [.kw_if, .kw_for] {
		return p.comptime_start(Scoped{marker, Scope{}})
	}
	if current in [.directive, .semicolon] {
		p.bump()
		return p.complete(marker, .directive)
	}
	match current {
		.kw_for { return p.for_statement(marker) }
		.kw_defer { return p.defer_statement(marker) }
		.kw_assert {
			p.bump()
			expr := Expression{ rules: line_expression }
			message := Rule[Marker](Parser.assert_message)
			return p.call(expr, Parser.expression, marker, message)
		}
		else {}
	}
	if current == .identifier && p.peek() == .colon {
		return p.labeled_statement(marker)
	}
	return p.simple_statement(marker)
}

fn (mut p Parser) simple_statement(marker Marker) Dispatch {
	current := p.current()
	mut kind := match current {
		.kw_return { Kind.return_statement }
		.kw_break { Kind.break_statement }
		.kw_continue { Kind.continue_statement }
		.kw_goto { Kind.goto_statement }
		.kw_mut, .kw_static, .kw_shared, .kw_atomic, .kw_volatile {
			Kind.local_declaration
		}
		.right_paren, .right_bracket, .comma, .colon, .range { Kind.error }
		.string_end, .interpolation_end { Kind.error }
		else { Kind.expression_statement }
	}
	if current == .kw_shared && p.peek() != .identifier {
		kind = .expression_statement
	}
	if kind in [.break_statement, .continue_statement, .goto_statement] {
		return p.jump_statement(marker, kind)
	}
	if kind == .error {
		p.report(.unexpected_token, .eof)
		p.bump()
		return p.complete(marker, kind)
	}
	if kind == .local_declaration {
		return p.local_declaration(marker)
	}
	expr := Expression{ rules: line_expression }
	node := Node{marker, kind}
	if kind == .return_statement {
		p.bump()
		ended := p.line_break || p.current() in [.right_brace, .semicolon, .eof]
		if ended {
			return p.statement_end(node)
		}
		return p.call(expr, Parser.values, node, Parser.statement_end)
	}
	statement := Statement{node, line_expression, true}
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) local_declaration(marker Marker) Dispatch {
	for {
		current := p.current()
		modifier := current in [.kw_mut, .kw_static, .kw_volatile]
		sharing := current in [.kw_shared, .kw_atomic]
		if !modifier && !sharing { break }
		if sharing && p.peek() != .identifier { break }
		p.bump()
	}
	node := Node{marker, .local_declaration}
	statement := Statement{node, line_expression, true}
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) values(expr Expression) Dispatch {
	return p.value_items(Values{p.events.start(), expr.rules})
}

fn (mut p Parser) value_items(values Values) Dispatch {
	if p.current() == .kw_mut {
		p.bump()
	}
	expr := Expression{ rules: values.rules }
	return p.call(expr, Parser.expression, values, Parser.value_end)
}

fn (mut p Parser) value_end(values Values) Dispatch {
	boundary := values.rules.lines == .statement && p.line_break
	if p.current() != .comma || boundary {
		return p.complete(values.marker, .expression_list)
	}
	p.bump()
	return p.queue(values, Parser.value_items)
}

fn (mut p Parser) statement_value(stmt Statement) Dispatch {
	mut node := stmt.node
	if kind := p.assignment_kind() {
		p.bump()
		node = Node{node.marker, kind}
		expr := Expression{ rules: stmt.rules }
		if stmt.separated {
			return p.call(expr, Parser.values, node, Parser.statement_end)
		}
		return p.call(expr, Parser.values, node, Parser.finish)
	}
	if node.kind == .local_declaration {
		p.expect(.declare)
	}
	if stmt.separated {
		return p.statement_end(node)
	}
	return p.complete(node.marker, node.kind)
}

fn (p &Parser) assignment_kind() ?Kind {
	if p.line_break {
		return none
	}
	match p.current() {
		.declare { return Kind.local_declaration }
		.assign, .plus_assign, .minus_assign, .star_assign, .slash_assign,
		.percent_assign, .and_assign, .or_assign, .xor_assign,
		.left_shift_assign, .right_shift_assign, .unsigned_shift_assign,
		.power_assign, .logical_and_assign, .logical_or_assign {
		}
		else { return none }
	}
	return Kind.assignment_statement
}

fn (mut p Parser) separator() {
	if p.current() in [.eof, .right_brace, .right_paren, .kw_else] {
		return
	}
	if p.current() == .semicolon || !p.line_break {
		p.expect(.semicolon)
	}
}

fn (mut p Parser) block_boundary() bool {
	if p.current() == .kw_type {
		return false
	}
	if p.current() in [.right_brace, .kw_else, .eof] {
		return true
	}
	local_kind := p.current() in [.kw_struct, .kw_union, .kw_enum, .kw_type]
	local_type := local_kind && p.peek() == .identifier
	return p.declaration_start() && !local_type
}
