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

fn (mut p Parser) sql_task(task Task) {
	match task.step {
		.sql_body { p.sql_body(task.marker) }
		.sql_statements { p.sql_statements(task.marker) }
		.sql_from, .sql_into { p.sql_target(task) }
		.sql_clauses { p.sql_clauses(task.marker) }
		.sql_clause_end { p.sql_clause_end(task.marker) }
		.sql_set, .sql_assignment_end { p.sql_set(task) }
		else {}
	}
}

fn (mut p Parser) sql_start(marker int) {
	p.bump()
	p.tasks << Task{ step: .sql_body, marker: marker }
	p.tasks << Task{ step: .expression, context: .head }
}

fn (mut p Parser) sql_body(marker int) {
	p.tasks << Task{ step: .complete, marker: marker, kind: .sql_expression }
	body := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(body, .sql_body)
		return
	}
	p.bump()
	p.tasks << Task{ step: .sql_statements, marker: body }
}

fn (mut p Parser) sql_statements(marker int) {
	if p.current() in [.right_brace, .eof] || p.declaration_start() {
		p.expect(.right_brace)
		p.complete(marker, .sql_body)
		return
	}
	p.tasks << Task{ step: .sql_statements, marker: marker }
	if p.current() == .semicolon {
		p.bump()
		return
	}
	statement := p.start()
	dynamic := p.token_word(p.cursor, 'dynamic')
	context := if dynamic { Context.sql_dynamic } else { Context.sql }
	if dynamic {
		p.bump()
	}
	p.tasks << Task{ step: .sql_clauses, marker: statement }
	current := p.current()
	if current == .kw_select {
		p.bump()
		p.tasks << Task{ step: .sql_from }
		if p.token_word(p.cursor, 'distinct') {
			p.bump()
		}
		if p.token_word(p.cursor, 'from') {
			return
		}
		if p.current() == .star {
			p.bump()
			return
		}
		p.tasks << Task{ step: .values, context: .sql }
		return
	}
	if p.token_word(p.cursor, 'insert') || p.token_word(p.cursor, 'upsert') {
		p.bump()
		p.tasks << Task{ step: .sql_into }
		p.tasks << Task{ step: .expression, context: .sql }
		return
	}
	if p.token_word(p.cursor, 'update') {
		p.bump()
		p.tasks << Task{ step: .sql_set, context: context }
		p.tasks << Task{ step: .type_expression }
		return
	}
	if p.token_word(p.cursor, 'delete') {
		p.bump()
		p.tasks << Task{ step: .sql_from }
		return
	}
	if p.token_word(p.cursor, 'create') || p.token_word(p.cursor, 'drop') {
		p.bump()
		p.sql_word('table')
		p.tasks << Task{ step: .type_expression }
		return
	}
	p.report(.unexpected_token, .kw_select)
	p.bump()
}

fn (mut p Parser) sql_word(word string) {
	if p.token_word(p.cursor, word) {
		p.bump()
	} else {
		p.report(.expected_token, .identifier)
		p.complete(p.start(), .missing)
	}
}

fn (mut p Parser) sql_target(task Task) {
	word := if task.step == .sql_into { 'into' } else { 'from' }
	marker := p.start()
	p.sql_word(word)
	p.tasks << Task{ step: .complete, marker: marker, kind: .sql_clause }
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) sql_clauses(marker int) {
	word := p.sql_clause_word()
	if word == '' {
		p.complete(marker, .sql_statement)
		return
	}
	p.tasks << Task{ step: .sql_clauses, marker: marker }
	clause := p.start()
	p.bump()
	if word in ['order', 'group'] {
		p.sql_word('by')
	}
	p.tasks << Task{ step: .sql_clause_end, marker: clause }
	qualified_join := word in ['left', 'right', 'inner', 'full', 'cross']
	if qualified_join && p.token_word(p.cursor, 'outer') {
		p.bump()
	}
	if qualified_join {
		p.sql_word('join')
	}
	if qualified_join || word == 'join' {
		p.tasks << Task{ step: .type_expression }
		return
	}
	if p.current() == .left_brace {
		p.construction(p.start(), .query_expression)
		return
	}
	p.tasks << Task{ step: .values, context: .sql }
}

fn (p &Parser) sql_clause_word() string {
	for word in sql_clause_words {
		if p.token_word(p.cursor, word) {
			return word
		}
	}
	return ''
}

fn (mut p Parser) sql_clause_end(marker int) {
	if p.token_word(p.cursor, 'asc') || p.token_word(p.cursor, 'desc') {
		p.bump()
	}
	p.complete(marker, .sql_clause)
}

fn (mut p Parser) sql_set(task Task) {
	if task.step == .sql_set {
		marker := p.start()
		p.sql_word('set')
		p.tasks << Task{ step: .complete, marker: marker, kind: .sql_clause }
		if task.context == .sql_dynamic {
			p.tasks << Task{ step: .expression, context: .sql }
			return
		}
	}
	if task.step == .sql_assignment_end {
		if p.current() != .comma {
			return
		}
		p.bump()
	}
	p.tasks << Task{ step: .sql_assignment_end }
	marker := p.start()
	p.expect(.identifier)
	p.expect(.assign)
	p.tasks << Task{ step: .complete, marker: marker, kind: .field_initializer }
	p.tasks << Task{ step: .expression, context: .sql }
}

fn (mut p Parser) sql_operator(task Task) bool {
	mut index := p.cursor
	if p.current() == .bang {
		index = p.significant_after(index)
	}
	pattern := p.token_word(index, 'like') || p.token_word(index, 'ilike')
	matched := pattern || p.input.kinds[index] == .kw_is
	if !matched || u8(task.power) > u8(Power.comparison) {
		return false
	}
	marker := p.precede()
	if index != p.cursor {
		p.bump()
	}
	p.bump()
	if p.token_word(p.cursor, 'like') || p.token_word(p.cursor, 'not') {
		p.bump()
	}
	p.tasks << Task{ ...task, step: .tail }
	finish := Task{
		step:   .complete
		marker: marker
		kind:   .sql_binary_expression
	}
	p.tasks << finish
	p.tasks << Task{ step: .expression, power: .sum, context: .sql }
	return true
}
