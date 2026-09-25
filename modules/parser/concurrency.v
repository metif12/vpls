module parser

import modules.syntax { Kind }

fn (mut p Parser) lock_expression(marker int) {
	p.tasks << Task{ step: .complete, marker: marker, kind: .lock_expression }
	p.tasks << Task{ step: .block_start }
	p.lock_group()
}

fn (mut p Parser) lock_group() {
	clause := p.start()
	p.bump()
	if p.current() == .left_brace {
		p.complete(clause, .lock_clause)
		return
	}
	p.tasks << Task{ step: .lock_clause, marker: clause }
}

fn (mut p Parser) lock_clause(task Task) {
	if task.step == .lock_clause {
		p.tasks << Task{ ...task, step: .lock_separator }
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	if p.current() == .comma {
		p.bump()
		p.tasks << Task{ ...task, step: .lock_clause }
		return
	}
	p.complete(task.marker, .lock_clause)
	mixed := p.current() == .semicolon && p.peek() in [.kw_lock, .kw_rlock]
	if mixed {
		p.bump()
		p.lock_group()
	}
}

fn (mut p Parser) select_expression(marker int) {
	p.bump()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(marker, .select_expression)
		return
	}
	p.tasks << Task{ step: .complete, marker: marker, kind: .select_expression }
	body := p.start()
	p.bump()
	p.tasks << Task{ step: .select_branches, marker: body }
}

fn (mut p Parser) select_branches(marker int) {
	current := p.current()
	closing := match current {
		.right_brace, .right_paren, .right_bracket, .eof { true }
		.interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
	if closing {
		p.expect(.right_brace)
		p.complete(marker, .select_body)
		return
	}
	p.tasks << Task{ step: .select_branches, marker: marker }
	if current == .semicolon {
		p.bump()
		return
	}
	if current in [.comma, .colon, .range] {
		invalid := p.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(invalid, .error)
		return
	}
	branch := p.start()
	p.tasks << Task{ step: .complete, marker: branch, kind: .select_branch }
	p.tasks << Task{ step: .block_start }
	if current == .kw_else {
		p.bump()
		return
	}
	header := p.start()
	p.tasks << Task{ step: .select_value, marker: header }
	p.tasks << Task{ step: .expression, context: .head }
}

fn (mut p Parser) select_value(marker int) {
	mut kind := Kind.condition_clause
	if assignment := p.assignment_kind() {
		kind = assignment
		p.bump()
		p.tasks << Task{ step: .complete, marker: marker, kind: kind }
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	p.complete(marker, kind)
}
