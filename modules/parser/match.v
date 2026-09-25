module parser

fn (mut p Parser) matching(task Task) {
	if task.step == .match_range {
		finish := Task{ ...task, step: .complete, kind: .match_pattern }
		p.tasks << finish
		p.range_expression(.ellipsis)
		return
	}
	match task.step {
		.match_body { p.match_body(task) }
		.match_branches { p.match_branches(task) }
		.match_patterns, .match_separator { p.match_patterns(task) }
		else {}
	}
}

fn (mut p Parser) match_body(task Task) {
	marker := task.marker
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(marker, .match_expression)
		return
	}
	p.tasks << Task{ step: .complete, marker: marker, kind: .match_expression }
	body := p.start()
	p.bump()
	p.tasks << Task{ ...task, step: .match_branches, marker: body }
}

fn (mut p Parser) match_branches(task Task) {
	marker := task.marker
	if p.current() == .dollar && p.peek() == .kw_else {
		p.bump()
	}
	kind := p.current()
	closing := match kind {
		.right_brace, .right_paren, .right_bracket, .eof { true }
		.interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
	if closing {
		p.expect(.right_brace)
		p.complete(marker, .match_body)
		return
	}
	p.tasks << task
	if kind == .semicolon {
		p.bump()
		return
	}
	if kind in [.comma, .colon, .range] {
		invalid := p.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(invalid, .error)
		return
	}
	branch := p.start()
	p.tasks << Task{ step: .complete, marker: branch, kind: .match_branch }
	if task.context in [.file, .member] {
		p.tasks << Task{ ...task, step: .comptime_body, marker: -1 }
	} else {
		p.tasks << Task{ step: .block_start }
	}
	if kind == .kw_else {
		p.bump()
		return
	}
	patterns := p.start()
	p.tasks << Task{ step: .match_patterns, marker: patterns }
}

fn (mut p Parser) match_patterns(task Task) {
	if task.step == .match_separator {
		if p.current() != .comma || p.line_break {
			p.complete(task.marker, .match_patterns)
			return
		}
		p.bump()
	}
	p.tasks << Task{ ...task, step: .match_separator }
	pattern := p.start()
	p.tasks << Task{ step: .match_range, marker: pattern }
	p.tasks << Task{ step: .expression, context: .pattern }
}
