module parser

fn (mut p Parser) lock_expression(marker int) Parsed {
	node := Node{marker, .lock_expression}
	return p.call(0, Parser.lock_group, node, Parser.block_finish)
}

fn (mut p Parser) lock_group(_ int, _ Parsed) Parsed {
	clause := p.start()
	p.bump()
	if p.current() == .left_brace {
		return p.complete(clause, .lock_clause)
	}
	return p.lock_clause(clause, Parsed{})
}

fn (mut p Parser) lock_clause(marker int, _ Parsed) Parsed {
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.lock_separator)
}

fn (mut p Parser) lock_separator(marker int, _ Parsed) Parsed {
	if p.current() == .comma {
		p.bump()
		return p.tail_call(marker, Parser.lock_clause)
	}
	clause := p.complete(marker, .lock_clause)
	mixed := p.current() == .semicolon && p.peek() in [.kw_lock, .kw_rlock]
	if mixed {
		p.bump()
		return p.tail_call(0, Parser.lock_group)
	}
	return clause
}

fn (mut p Parser) select_expression(marker int) Parsed {
	p.bump()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(marker, .select_expression)
	}
	body := p.start()
	p.bump()
	node := Node{marker, .select_expression}
	return p.call(body, Parser.select_branches, node, Parser.finish)
}

fn (mut p Parser) select_branches(marker int, _ Parsed) Parsed {
	current := p.current()
	if p.branch_boundary() {
		p.expect(.right_brace)
		return p.complete(marker, .select_body)
	}
	if current == .semicolon {
		p.bump()
		return p.tail_call(marker, Parser.select_branches)
	}
	if current in [.comma, .colon, .range] {
		invalid := p.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(invalid, .error)
		return p.tail_call(marker, Parser.select_branches)
	}
	sequence := Sequence[Node]{Node{marker, .select_body}, p.cursor}
	return p.call(0, Parser.select_branch, sequence, Parser.select_next)
}

fn (mut p Parser) select_branch(_ int, _ Parsed) Parsed {
	branch := Node{p.start(), .select_branch}
	if p.current() == .kw_else {
		p.bump()
		return p.call(0, Parser.block, branch, Parser.finish)
	}
	return p.call(0, Parser.select_header, branch, Parser.block_finish)
}

fn (mut p Parser) select_header(_ int, _ Parsed) Parsed {
	marker := p.start()
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.select_value)
}

fn (mut p Parser) select_value(marker int, _ Parsed) Parsed {
	if assignment := p.assignment_kind() {
		p.bump()
		expr := Expression{ rules: head_expression }
		node := Node{marker, assignment}
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	return p.complete(marker, .condition_clause)
}

fn (mut p Parser) select_next(list Sequence[Node], _ Parsed) Parsed {
	if !p.branch_boundary() {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state.marker, Parser.select_branches)
}
