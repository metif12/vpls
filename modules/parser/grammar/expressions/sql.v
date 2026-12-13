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

fn (mut p TokenCursor) sql_query() bool {
	return p.word(p.cursor) == 'sql' && p.peek() == .identifier
}

fn (mut p Parser) sql_start(marker Marker) Dispatch {
	p.bump()
	p.pending << Node{marker, .sql_expression}
	return p.wrap(ListStart{ kind: .sql_body }, head_expr)
}

fn (mut p Parser) sql_statement() Dispatch {
	p.wait(p.builder.start(), Parser.sql_clauses)
	dynamic := p.word(p.cursor) == 'dynamic'
	if dynamic {
		p.bump()
	}
	word := p.word(p.cursor)
	match word {
		'insert', 'upsert' {
			p.bump()
			return p.then(sql_expr, true, Parser.sql_target)
		}
		'update' {
			p.bump()
			return p.then(TypeMode.normal, dynamic, Parser.sql_set)
		}
		'delete' {
			p.bump()
			return p.sql_target(false)
		}
		'create', 'drop' {
			p.bump()
			p.sql_word('table')
			return TypeMode.normal
		}
		else {}
	}
	if p.current() != .kw_select {
		p.report(.unexpected_token, .kw_select)
		return p.advance()
	}
	p.bump()
	if p.word(p.cursor) == 'distinct' {
		p.bump()
	}
	if p.word(p.cursor) == 'from' || p.take(.star) {
		return p.sql_target(false)
	}
	return p.then(p.values(sql_expr), false, Parser.sql_target)
}

fn (mut p Parser) sql_word(word string) {
	if p.word(p.cursor) == word {
		p.bump()
	} else {
		p.missing(.expected_token, .identifier)
	}
}

fn (mut p Parser) sql_target(into bool) Dispatch {
	word := if into { 'into' } else { 'from' }
	marker := p.builder.start()
	p.sql_word(word)
	return p.wrap(Node{marker, .sql_clause}, TypeMode.normal)
}

fn (mut p Parser) sql_clauses(marker Marker) Dispatch {
	word := p.word(p.cursor)
	if word !in sql_clause_words {
		return p.complete(marker, .sql_statement)
	}
	p.wait(marker, Parser.sql_clauses)
	clause := p.open()
	if word in ['order', 'group'] {
		p.sql_word('by')
	}
	qualified_join := word in ['left', 'right', 'inner', 'full', 'cross']
	if qualified_join && p.word(p.cursor) == 'outer' {
		p.bump()
	}
	if qualified_join {
		p.sql_word('join')
	}
	if qualified_join || word == 'join' {
		return p.then(TypeMode.normal, clause, Parser.sql_clause_end)
	}
	if p.current() == .left_brace {
		node := Node{p.builder.start(), .query_expression}
		construction := Invocation[Node]{node, Parser.construction}
		return p.then(construction, clause, Parser.sql_clause_end)
	}
	return p.then(p.values(sql_expr), clause, Parser.sql_clause_end)
}

fn (mut p Parser) sql_clause_end(marker Marker) Dispatch {
	if p.word(p.cursor) in ['asc', 'desc'] {
		p.bump()
	}
	return p.complete(marker, .sql_clause)
}

fn (mut p Parser) sql_set(dynamic bool) Dispatch {
	marker := p.builder.start()
	p.sql_word('set')
	node := Node{marker, .sql_clause}
	if dynamic {
		return p.wrap(node, sql_expr)
	}
	return Series{ marker: marker, kind: .sql_clause }.resume(mut p)
}

fn (mut p Parser) sql_operation(expr Expression) bool {
	mut index := p.cursor
	if p.current() == .bang {
		index = p.significant_after(index)
	}
	pattern := p.word(index) in ['like', 'ilike']
	matched := pattern || p.input.kinds[index] == .kw_is
	return matched && u8(expr.power) <= u8(Power.comparison)
}

fn (mut p Parser) sql_operator(expr Expression, left Completed) Dispatch {
	marker := p.builder.precede(left)
	p.take(.bang)
	p.bump()
	if p.word(p.cursor) in ['like', 'not'] {
		p.bump()
	}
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
