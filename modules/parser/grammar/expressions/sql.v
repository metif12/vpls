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

enum SqlClause {
	from_table
	into_table
	assignments
	dynamic_set
}

fn (clause SqlClause) resume(mut state Parser) Dispatch {
	marker := state.builder.start()
	node := Node{marker, .sql_clause}
	word := match clause {
		.from_table { 'from' }
		.into_table { 'into' }
		else { 'set' }
	}
	state.sql_word(word)
	if clause == .dynamic_set { return state.wrap(node, sql_expr) }
	if clause == .assignments {
		return Series{ marker: marker, kind: .sql_clause }
	}
	return state.wrap(node, TypeMode.normal)
}

fn (mut p Parser) sql_start(marker Marker) Dispatch {
	p.bump()
	p.pending << Node{marker, .sql_expression}
	return p.wrap(ListStart{ kind: .sql_body }, head_expr)
}

fn (mut p Parser) sql_statement() Dispatch {
	p.wait(p.builder.start(), Parser.sql_clauses)
	dynamic := p.word(p.cursor) == 'dynamic'

	if dynamic { p.bump() }
	word := p.word(p.cursor)
	if word in ['insert', 'upsert'] {
		p.bump()
		return p.wrap(SqlClause.into_table, sql_expr)
	}
	if word == 'update' {
		p.bump()
		next := if dynamic { SqlClause.dynamic_set } else { .assignments }
		return p.wrap(next, TypeMode.normal)
	}
	if word == 'delete' {
		p.bump()
		return SqlClause.from_table
	}
	if word in ['create', 'drop'] {
		p.bump()
		p.sql_word('table')
		return TypeMode.normal
	}

	if p.current() != .kw_select {
		p.report(.unexpected_token, .kw_select)
		return p.advance()
	}
	p.bump()
	if p.word(p.cursor) == 'distinct' { p.bump() }
	if p.word(p.cursor) == 'from' || p.take(.star) {
		return SqlClause.from_table
	}
	return p.wrap(SqlClause.from_table, p.values(sql_expr))
}

fn (mut p Parser) sql_word(word string) {
	if p.word(p.cursor) == word {
		p.bump()
	} else {
		p.missing(.expected_token, .identifier)
	}
}

fn (mut p Parser) sql_clauses(marker Marker) Dispatch {
	word := p.word(p.cursor)
	if word !in sql_clause_words {
		return p.complete(marker, .sql_statement)
	}
	p.wait(marker, Parser.sql_clauses)
	clause := p.open()
	if word in ['order', 'group'] { p.sql_word('by') }
	qualified_join := word in ['left', 'right', 'inner', 'full', 'cross']
	if qualified_join && p.word(p.cursor) == 'outer' { p.bump() }
	if qualified_join { p.sql_word('join') }
	p.wait(clause, Parser.sql_clause_end)
	if qualified_join || word == 'join' { return TypeMode.normal }
	if p.current() == .left_brace {
		node := Node{p.builder.start(), .query_expression}
		return p.construction(node)
	}
	return p.values(sql_expr)
}

fn (mut p Parser) sql_clause_end(marker Marker) Dispatch {
	if p.word(p.cursor) in ['asc', 'desc'] { p.bump() }
	return p.complete(marker, .sql_clause)
}

fn (mut p Parser) sql_operator(expr Expression, left Completed) Dispatch {
	marker := p.builder.precede(left)
	p.take(.bang)
	p.bump()
	if p.word(p.cursor) in ['like', 'not'] { p.bump() }
	operand := Expression{Power.sum, sql_expr.rules}
	p.pending << ExpressionTail(expr)
	return p.wrap(Node{marker, .sql_binary_expression}, operand)
}

fn (mut p Parser) sql_assignment() Dispatch {
	marker := p.builder.start()
	p.expect(.identifier)
	p.expect(.assign)
	return p.wrap(Node{marker, .field_initializer}, sql_expr)
}
