module parser

fn (mut p Parser) match_expression(marker int) Parsed {
	p.bump()
	if p.current() == .kw_mut {
		p.bump()
	}
	expr := Expression{ rules: head_expression }
	scoped := Scoped{marker, Scope{}}
	return p.call(expr, Parser.expression, scoped, Parser.match_body)
}

fn (mut p Parser) match_body(scoped Scoped, _ Parsed) Parsed {
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(scoped.marker, .match_expression)
	}
	node := Node{scoped.marker, .match_expression}
	body := p.start()
	p.bump()
	branches := Scoped{body, scoped.scope}
	return p.call(branches, Parser.match_branches, node, Parser.finish)
}

fn (mut p Parser) match_branches(scoped Scoped, _ Parsed) Parsed {
	if p.current() == .dollar && p.peek() == .kw_else {
		p.bump()
	}
	kind := p.current()
	if p.branch_boundary() {
		p.expect(.right_brace)
		return p.complete(scoped.marker, .match_body)
	}
	if kind == .semicolon {
		p.bump()
		return p.tail_call(scoped, Parser.match_branches)
	}
	if kind in [.comma, .colon, .range] {
		invalid := p.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(invalid, .error)
		return p.tail_call(scoped, Parser.match_branches)
	}
	sequence := Sequence[Scoped]{scoped, p.cursor}
	return p.call(scoped.scope, Parser.match_branch, sequence, Parser.match_next)
}

fn (mut p Parser) match_branch(scope Scope, _ Parsed) Parsed {
	branch := p.start()
	scoped := Scoped{branch, scope}
	if p.current() == .kw_else {
		p.bump()
		return p.match_block(scoped, Parsed{})
	}
	patterns := p.start()
	return p.call(patterns, Parser.match_patterns, scoped, Parser.match_block)
}

fn (mut p Parser) match_block(scoped Scoped, _ Parsed) Parsed {
	node := Node{scoped.marker, .match_branch}
	if scoped.scope.site in [.file, .member] {
		return p.call(scoped.scope, Parser.comptime_body, node, Parser.finish)
	}
	return p.call(0, Parser.block, node, Parser.finish)
}

fn (mut p Parser) match_patterns(marker int, _ Parsed) Parsed {
	return p.call(0, Parser.match_pattern, marker, Parser.match_separator)
}

fn (mut p Parser) match_separator(marker int, _ Parsed) Parsed {
	if p.current() != .comma || p.line_break {
		return p.complete(marker, .match_patterns)
	}
	p.bump()
	return p.tail_call(marker, Parser.match_patterns)
}

fn (mut p Parser) match_pattern(_ int, _ Parsed) Parsed {
	expr := Expression{ rules: pattern_expression }
	return p.call(expr, Parser.expression, p.start(), Parser.match_range)
}

fn (mut p Parser) match_range(marker int, result Parsed) Parsed {
	node := Node{marker, .match_pattern}
	return p.call_with(true, Parser.range_tail, result, node, Parser.finish)
}

fn (mut p Parser) branch_boundary() bool {
	return match p.current() {
		.right_brace, .right_paren, .right_bracket, .eof { true }
		.interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) match_next(list Sequence[Scoped], _ Parsed) Parsed {
	if !p.branch_boundary() {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state, Parser.match_branches)
}
