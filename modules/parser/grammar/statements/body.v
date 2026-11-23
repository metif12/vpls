module parser

import modules.syntax { Marker, Kind }

struct Statement {
	marker    Marker @[required]
	kind      Kind
	rules     ExprRules
	separated bool
}

fn (stmt Statement) resume(mut p Parser) Dispatch {
	mut node := Node{stmt.marker, stmt.kind}
	if kind := p.assignment_kind() {
		p.bump()
		node = Node{node.marker, kind}
		expr := Expression{ rules: stmt.rules }
		if stmt.separated {
			return p.then(p.values(expr), node, Parser.statement_end)
		}
		return p.wrap(node, p.values(expr))
	}
	if node.kind == .local_declaration {
		p.expect(.declare)
	}
	if stmt.separated {
		return p.statement_end(node)
	}
	return node.resume(mut p)
}

fn (mut p Parser) statement_end(node Node) Dispatch {
	current := p.current()
	if p.take(.semicolon) { return node.resume(mut p) }
	if p.line_break || current in [.eof, .right_brace, .right_paren, .kw_else] {
		return node.resume(mut p)
	}
	attributed := node.kind in [.local_declaration, .assignment_statement]
	if attributed && current == .attribute_start {
		return p.then(AttributePlacement.trailing, node, Parser.statement_close)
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
	if !sequential || !continued {
		p.separator()
	}
	return node.resume(mut p)
}

fn (mut p Parser) block() Dispatch {
	return p.braced(.block, Scope{})
}

fn (mut p Parser) block_finish(node Node) Dispatch {
	return p.wrap(node, Entry{Parser.block})
}

fn (mut p Parser) statement() Dispatch {
	current := p.current()
	if current == .left_brace && !p.map_literal_start() {
		return p.block()
	}
	marker := p.builder.start()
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
			message := Rule[Marker](Parser.assert_message)
			return p.then(line_expr, marker, message)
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
	node := Node{marker, kind}
	if kind == .return_statement {
		p.bump()
		ended := p.line_break || p.current() in [.right_brace, .semicolon, .eof]
		if ended {
			return p.statement_end(node)
		}
		return p.then(p.values(line_expr), node, Parser.statement_end)
	}
	statement := Statement{marker, kind, line_expr.rules, true}
	return p.wrap(statement, p.values(line_expr))
}

fn (mut p Parser) local_declaration(marker Marker) Dispatch {
	for {
		current := p.current()
		modifier := current in [.kw_mut, .kw_static, .kw_volatile]
		sharing := current in [.kw_shared, .kw_atomic]
		if !modifier && !sharing {
			break
		}
		if sharing && p.peek() != .identifier {
			break
		}
		p.bump()
	}
	statement := Statement{marker, .local_declaration, line_expr.rules, true}
	return p.wrap(statement, p.values(line_expr))
}

fn (p &Parser) assignment_kind() ?Kind {
	if p.line_break {
		return none
	}
	set := Kind.assignment_statement
	return match p.current() {
		.declare { Kind.local_declaration }
		.assign, .plus_assign, .minus_assign { set }
		.star_assign, .slash_assign, .percent_assign, .power_assign { set }
		.and_assign, .or_assign, .xor_assign { set }
		.left_shift_assign, .right_shift_assign, .unsigned_shift_assign { set }
		.logical_and_assign, .logical_or_assign { set }
		else { none }
	}
}

fn (mut p Parser) separator() {
	if p.current() in [.eof, .right_brace, .right_paren, .kw_else] {
		return
	}
	if p.current() == .semicolon || !p.line_break {
		p.expect(.semicolon)
	}
}
