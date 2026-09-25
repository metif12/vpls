module parser

import modules.syntax { Kind }

struct Values {
	marker int
	rules  ExprRules
}

struct Statement {
	node      Node
	rules     ExprRules
	separated bool
}

fn (mut p Parser) statement_end(node Node, _ Parsed) Parsed {
	continued := node.kind == .assignment_statement && p.current() == .identifier
	if !continued {
		p.separator()
	}
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) block(_ int, _ Parsed) Parsed {
	marker := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(marker, .block)
	}
	p.bump()
	return p.tail_call(marker, Parser.block_items)
}

fn (mut p Parser) block_items(marker int, _ Parsed) Parsed {
	if p.block_boundary() {
		p.expect(.right_brace)
		return p.complete(marker, .block)
	}
	if p.current() == .semicolon {
		p.bump()
		return p.tail_call(marker, Parser.block_items)
	}
	sequence := Sequence[Node]{Node{marker, .block}, p.cursor}
	return p.call(0, Parser.statement, sequence, Parser.block_next)
}

fn (mut p Parser) block_next(list Sequence[Node], _ Parsed) Parsed {
	if !p.block_boundary() {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state.marker, Parser.block_items)
}

fn (mut p Parser) statement(_ int, _ Parsed) Parsed {
	current := p.current()
	if current == .left_brace && !p.map_literal_start() {
		return p.block(0, Parsed{})
	}
	marker := p.start()
	local_type := current in [.kw_struct, .kw_union, .kw_enum, .kw_type]
	if local_type && p.peek() == .identifier {
		return p.file_declaration(marker, Parsed{})
	}
	if current == .dollar && p.peek() in [.kw_if, .kw_for] {
		return p.comptime_start(Scoped{marker, Scope{}}, Parsed{})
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
			return p.call(expr, Parser.expression, marker, Parser.assert_message)
		}
		else {}
	}
	if current == .identifier && p.peek() == .colon {
		return p.labeled_statement(marker)
	}
	return p.simple_statement(marker)
}

fn (mut p Parser) simple_statement(marker int) Parsed {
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
			return p.statement_end(node, Parsed{})
		}
		return p.call(expr, Parser.values, node, Parser.statement_end)
	}
	statement := Statement{node, line_expression, true}
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) local_declaration(marker int) Parsed {
	for {
		current := p.current()
		modifier := current in [.kw_mut, .kw_static, .kw_volatile]
		if !modifier && current !in [.kw_shared, .kw_atomic] {
			break
		}
		p.bump()
	}
	node := Node{marker, .local_declaration}
	statement := Statement{node, line_expression, true}
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) values(expr Expression, _ Parsed) Parsed {
	return p.value_items(Values{p.start(), expr.rules}, Parsed{})
}

fn (mut p Parser) value_items(values Values, _ Parsed) Parsed {
	if p.current() == .kw_mut {
		p.bump()
	}
	expr := Expression{ rules: values.rules }
	return p.call(expr, Parser.expression, values, Parser.value_end)
}

fn (mut p Parser) value_end(values Values, _ Parsed) Parsed {
	boundary := values.rules.lines == .statement && p.line_break
	if p.current() != .comma || boundary {
		return p.complete(values.marker, .expression_list)
	}
	p.bump()
	return p.tail_call(values, Parser.value_items)
}

fn (mut p Parser) statement_value(stmt Statement, _ Parsed) Parsed {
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
		return p.statement_end(node, Parsed{})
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
