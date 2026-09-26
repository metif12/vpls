module parser

import modules.syntax { Completed, Marker }

const sql_clause_words = [
	'where',
	'order',
	'group',
	'having',
	'limit',
	'offset',
	'returning',
	'join',
	'left',
	'right',
	'inner',
	'full',
	'cross',
	'on',
]!

fn (mut p Parser) sql_start(marker Marker) Dispatch {
	p.bump()
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.sql_body)
}

fn (mut p Parser) sql_body(marker Marker) Dispatch {
	body := p.events.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.events.complete(body, .sql_body)
		return p.complete(marker, .sql_expression)
	}
	p.bump()
	node := Node{marker, .sql_expression}
	return p.call(body, Parser.sql_statements, node, Parser.finish)
}

fn (mut p Parser) sql_statements(marker Marker) Dispatch {
	if p.current() in [.right_brace, .eof] || p.declaration_start() {
		p.expect(.right_brace)
		return p.complete(marker, .sql_body)
	}
	if p.current() == .semicolon {
		p.bump()
		return p.queue(marker, Parser.sql_statements)
	}
	p.repeat(Node{marker, .sql_body}, Parser.sql_next)
	return Dispatch{Parser.sql_statement}
}

fn (mut p Parser) sql_next(list Node, checkpoint Checkpoint) Dispatch {
	if p.current() !in [.right_brace, .eof] && !p.declaration_start() {
		p.progress(checkpoint)
	}
	return p.queue(list.marker, Parser.sql_statements)
}

fn (mut p Parser) sql_statement() Dispatch {
	statement := p.events.start()
	return p.then(Parser.sql_head, statement, Parser.sql_clauses)
}

fn (mut p Parser) sql_head() Dispatch {
	dynamic := p.token_word(p.cursor, 'dynamic')
	if dynamic {
		p.bump()
	}
	expr := Expression{ rules: sql_expression }
	if p.token_word(p.cursor, 'insert') || p.token_word(p.cursor, 'upsert') {
		p.bump()
		return p.call(expr, Parser.expression, true, Parser.sql_target)
	}
	if p.token_word(p.cursor, 'update') {
		p.bump()
		return p.call(TypeMode.normal, Parser.parse_type, dynamic, Parser.sql_set)
	}
	if p.token_word(p.cursor, 'delete') {
		p.bump()
		return p.sql_target(false)
	}
	if p.token_word(p.cursor, 'create') || p.token_word(p.cursor, 'drop') {
		p.bump()
		p.sql_word('table')
		return p.queue(TypeMode.normal, Parser.parse_type)
	}
	if p.current() != .kw_select {
		p.report(.unexpected_token, .kw_select)
		p.bump()
		return p.advance()
	}
	p.bump()
	if p.token_word(p.cursor, 'distinct') {
		p.bump()
	}
	if p.token_word(p.cursor, 'from') {
		return p.sql_target(false)
	}
	if p.current() == .star {
		p.bump()
		return p.sql_target(false)
	}
	return p.call(expr, Parser.values, false, Parser.sql_target)
}

fn (mut p Parser) sql_word(word string) {
	if p.token_word(p.cursor, word) {
		p.bump()
	} else {
		p.report(.expected_token, .identifier)
		p.events.complete(p.events.start(), .missing)
	}
}

fn (mut p Parser) sql_target(into bool) Dispatch {
	word := if into { 'into' } else { 'from' }
	marker := p.events.start()
	p.sql_word(word)
	node := Node{marker, .sql_clause}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}

fn (mut p Parser) sql_clauses(marker Marker) Dispatch {
	word := p.sql_clause_word()
	if word == '' {
		return p.complete(marker, .sql_statement)
	}
	return p.then(Parser.sql_clause, marker, Parser.sql_clauses)
}

fn (mut p Parser) sql_clause() Dispatch {
	word := p.sql_clause_word()
	clause := p.events.start()
	p.bump()
	if word in ['order', 'group'] {
		p.sql_word('by')
	}
	qualified_join := word in ['left', 'right', 'inner', 'full', 'cross']
	if qualified_join && p.token_word(p.cursor, 'outer') {
		p.bump()
	}
	if qualified_join {
		p.sql_word('join')
	}
	if qualified_join || word == 'join' {
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, clause, Parser.sql_clause_end)
	}
	if p.current() == .left_brace {
		node := Node{p.events.start(), .query_expression}
		return p.call(node, Parser.construction, clause, Parser.sql_clause_end)
	}
	expr := Expression{ rules: sql_expression }
	return p.call(expr, Parser.values, clause, Parser.sql_clause_end)
}

fn (p &Parser) sql_clause_word() string {
	for word in sql_clause_words {
		if p.token_word(p.cursor, word) {
			return word
		}
	}
	return ''
}

fn (mut p Parser) sql_clause_end(marker Marker) Dispatch {
	if p.token_word(p.cursor, 'asc') || p.token_word(p.cursor, 'desc') {
		p.bump()
	}
	return p.complete(marker, .sql_clause)
}

fn (mut p Parser) sql_set(dynamic bool) Dispatch {
	marker := p.events.start()
	p.sql_word('set')
	node := Node{marker, .sql_clause}
	if dynamic {
		expr := Expression{ rules: sql_expression }
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	return p.queue(node, Parser.sql_assignments)
}

fn (mut p Parser) sql_assignments(clause Node) Dispatch {
	marker := p.events.start()
	p.expect(.identifier)
	p.expect(.assign)
	node := Node{marker, .field_initializer}
	expr := Expression{ rules: sql_expression }
	return p.wrap_then(expr, Parser.expression, node, clause, Parser.sql_set_next)
}

fn (mut p Parser) sql_set_next(clause Node) Dispatch {
	if p.current() != .comma {
		return p.finish(clause)
	}
	p.bump()
	return p.queue(clause, Parser.sql_assignments)
}

fn (mut p Parser) sql_operation(expr Expression) bool {
	mut index := p.cursor
	if p.current() == .bang {
		index = p.significant_after(index)
	}
	pattern := p.token_word(index, 'like') || p.token_word(index, 'ilike')
	matched := pattern || p.input.kinds[index] == .kw_is
	return matched && u8(expr.power) <= u8(Power.comparison)
}

fn (mut p Parser) sql_operator(expr Expression, left Completed) Dispatch {
	marker := p.events.precede(left)
	if p.current() == .bang {
		p.bump()
	}
	p.bump()
	if p.token_word(p.cursor, 'like') || p.token_word(p.cursor, 'not') {
		p.bump()
	}
	operand := Expression{Power.sum, sql_expression}
	node := Node{marker, .sql_binary_expression}
	return p.wrapped(operand, Parser.expression, node, expr, Parser.tail)
}
