module parser

import modules.syntax { Marker }

fn (mut p Parser) lock_expression(marker Marker) Dispatch {
	node := Node{marker, .lock_expression}
	p.pending << node
	p.pending << Entry{Parser.block}
	return p.lock_group()
}

fn (mut p Parser) lock_group() Dispatch {
	clause := p.open()
	if p.current() == .left_brace {
		return p.complete(clause, .lock_clause)
	}
	p.pending << Entry{Parser.lock_separator}
	return Series{ marker: clause, kind: .lock_clause }
}

fn (mut p Parser) lock_separator() Dispatch {
	mixed := p.current() == .semicolon && p.peek() in [.kw_lock, .kw_rlock]
	if mixed {
		p.bump()
		return Entry{ resume: Parser.lock_group }
	}
	return p.advance()
}

fn (mut p Parser) select_expression(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .select_expression}
	return p.branches(node, .select_body, Scope{})
}

fn (mut p Parser) select_branch() Dispatch {
	branch := Node{p.builder.start(), .select_branch}
	if p.take(.kw_else) {
		return p.block_finish(branch)
	}
	p.wait(branch, Parser.block_finish)
	marker := p.builder.start()
	return p.then(head_expr, marker, Parser.select_value)
}

fn (mut p Parser) select_value(marker Marker) Dispatch {
	if assignment := p.assignment_kind() {
		p.bump()
		return p.wrap(Node{marker, assignment}, head_expr)
	}
	return p.complete(marker, .condition_clause)
}
