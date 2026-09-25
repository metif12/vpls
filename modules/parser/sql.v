module parser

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

fn (mut p Parser) sql_start(marker int) Parsed {
	p.bump()
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.sql_body)
}

fn (mut p Parser) sql_body(marker int, _ Parsed) Parsed {
	body := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(body, .sql_body)
		return p.complete(marker, .sql_expression)
	}
	p.bump()
	node := Node{marker, .sql_expression}
	return p.call(body, Parser.sql_statements, node, Parser.finish)
}

fn (mut p Parser) sql_statements(marker int, _ Parsed) Parsed {
	if p.current() in [.right_brace, .eof] || p.declaration_start() {
		p.expect(.right_brace)
		return p.complete(marker, .sql_body)
	}
	if p.current() == .semicolon {
		p.bump()
		return p.tail_call(marker, Parser.sql_statements)
	}
	sequence := Sequence[Node]{Node{marker, .sql_body}, p.cursor}
	return p.call(0, Parser.sql_statement, sequence, Parser.sql_next)
}

fn (mut p Parser) sql_next(list Sequence[Node], _ Parsed) Parsed {
	if p.current() !in [.right_brace, .eof] && !p.declaration_start() {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state.marker, Parser.sql_statements)
}

fn (mut p Parser) sql_statement(_ int, _ Parsed) Parsed {
	statement := p.start()
	return p.call(0, Parser.sql_head, statement, Parser.sql_clauses)
}

fn (mut p Parser) sql_head(_ int, _ Parsed) Parsed {
	dynamic := p.token_word(p.cursor, 'dynamic')
	if dynamic {
		p.bump()
	}
	current := p.current()
	expr := Expression{ rules: sql_expression }
	if current == .kw_select {
		p.bump()
		if p.token_word(p.cursor, 'distinct') {
			p.bump()
		}
		if p.token_word(p.cursor, 'from') {
			return p.sql_target(false, Parsed{})
		}
		if p.current() == .star {
			p.bump()
			return p.sql_target(false, Parsed{})
		}
		return p.call(expr, Parser.values, false, Parser.sql_target)
	}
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
		return p.sql_target(false, Parsed{})
	}
	if p.token_word(p.cursor, 'create') || p.token_word(p.cursor, 'drop') {
		p.bump()
		p.sql_word('table')
		return p.tail_call(TypeMode.normal, Parser.parse_type)
	}
	p.report(.unexpected_token, .kw_select)
	p.bump()
	return Parsed{}
}

fn (mut p Parser) sql_word(word string) {
	if p.token_word(p.cursor, word) {
		p.bump()
	} else {
		p.report(.expected_token, .identifier)
		p.complete(p.start(), .missing)
	}
}

fn (mut p Parser) sql_target(into bool, _ Parsed) Parsed {
	word := if into { 'into' } else { 'from' }
	marker := p.start()
	p.sql_word(word)
	node := Node{marker, .sql_clause}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}

fn (mut p Parser) sql_clauses(marker int, _ Parsed) Parsed {
	word := p.sql_clause_word()
	if word == '' {
		return p.complete(marker, .sql_statement)
	}
	return p.call(0, Parser.sql_clause, marker, Parser.sql_clauses)
}

fn (mut p Parser) sql_clause(_ int, _ Parsed) Parsed {
	word := p.sql_clause_word()
	clause := p.start()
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
		node := Node{p.start(), .query_expression}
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

fn (mut p Parser) sql_clause_end(marker int, _ Parsed) Parsed {
	if p.token_word(p.cursor, 'asc') || p.token_word(p.cursor, 'desc') {
		p.bump()
	}
	return p.complete(marker, .sql_clause)
}

fn (mut p Parser) sql_set(dynamic bool, _ Parsed) Parsed {
	marker := p.start()
	p.sql_word('set')
	node := Node{marker, .sql_clause}
	if dynamic {
		expr := Expression{ rules: sql_expression }
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	return p.call(0, Parser.sql_assignments, node, Parser.finish)
}

fn (mut p Parser) sql_assignments(_ int, _ Parsed) Parsed {
	marker := p.start()
	p.expect(.identifier)
	p.expect(.assign)
	node := Node{marker, .field_initializer}
	expr := Expression{ rules: sql_expression }
	return p.wrapped(expr, Parser.expression, node, 0, Parser.sql_assignment_end)
}

fn (mut p Parser) sql_assignment_end(_ int, _ Parsed) Parsed {
	if p.current() != .comma {
		return Parsed{}
	}
	p.bump()
	return p.tail_call(0, Parser.sql_assignments)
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

fn (mut p Parser) sql_operator(expr Expression, left Parsed) Parsed {
	marker := p.precede(left)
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
