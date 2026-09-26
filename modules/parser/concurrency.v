module parser

import modules.syntax { Marker }

fn (mut p Parser) lock_expression(marker Marker) Dispatch {
	node := Node{marker, .lock_expression}
	return p.then(Parser.lock_group, node, Parser.block_finish)
}

fn (mut p Parser) lock_group() Dispatch {
	clause := p.events.start()
	p.bump()
	if p.current() == .left_brace {
		return p.complete(clause, .lock_clause)
	}
	return p.lock_clause(clause)
}

fn (mut p Parser) lock_clause(marker Marker) Dispatch {
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.lock_separator)
}

fn (mut p Parser) lock_separator(marker Marker) Dispatch {
	if p.current() == .comma {
		p.bump()
		return p.queue(marker, Parser.lock_clause)
	}
	clause := p.events.complete(marker, .lock_clause)
	mixed := p.current() == .semicolon && p.peek() in [.kw_lock, .kw_rlock]
	if mixed {
		p.bump()
		return Dispatch{Parser.lock_group}
	}
	return p.emit(clause)
}

fn (mut p Parser) select_expression(marker Marker) Dispatch {
	p.bump()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(marker, .select_expression)
	}
	body := p.events.start()
	p.bump()
	node := Node{marker, .select_expression}
	return p.call(body, Parser.select_branches, node, Parser.finish)
}

fn (mut p Parser) select_branches(marker Marker) Dispatch {
	current := p.current()
	if p.branch_boundary() {
		p.expect(.right_brace)
		return p.complete(marker, .select_body)
	}
	if current == .semicolon {
		p.bump()
		return p.queue(marker, Parser.select_branches)
	}
	if current in [.comma, .colon, .range] {
		invalid := p.events.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.events.complete(invalid, .error)
		return p.queue(marker, Parser.select_branches)
	}
	p.repeat(Node{marker, .select_body}, Parser.select_next)
	return Dispatch{Parser.select_branch}
}

fn (mut p Parser) select_branch() Dispatch {
	branch := Node{p.events.start(), .select_branch}
	if p.current() == .kw_else {
		p.bump()
		return p.then(Parser.block, branch, Parser.finish)
	}
	return p.then(Parser.select_header, branch, Parser.block_finish)
}

fn (mut p Parser) select_header() Dispatch {
	marker := p.events.start()
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.select_value)
}

fn (mut p Parser) select_value(marker Marker) Dispatch {
	if assignment := p.assignment_kind() {
		p.bump()
		expr := Expression{ rules: head_expression }
		node := Node{marker, assignment}
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	return p.complete(marker, .condition_clause)
}

fn (mut p Parser) select_next(list Node, checkpoint Checkpoint) Dispatch {
	if !p.branch_boundary() {
		p.progress(checkpoint)
	}
	return p.queue(list.marker, Parser.select_branches)
}
