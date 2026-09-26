module parser

import modules.syntax { Completed, Marker }

fn (mut p Parser) match_expression(marker Marker) Dispatch {
	p.bump()
	if p.current() == .kw_mut {
		p.bump()
	}
	expr := Expression{ rules: head_expression }
	scoped := Scoped{marker, Scope{}}
	return p.call(expr, Parser.expression, scoped, Parser.match_body)
}

fn (mut p Parser) match_body(scoped Scoped) Dispatch {
	if p.current() != .left_brace {
		p.expect(.left_brace)
		return p.complete(scoped.marker, .match_expression)
	}
	node := Node{scoped.marker, .match_expression}
	body := p.events.start()
	p.bump()
	branches := Scoped{body, scoped.scope}
	return p.call(branches, Parser.match_branches, node, Parser.finish)
}

fn (mut p Parser) match_branches(scoped Scoped) Dispatch {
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
		return p.queue(scoped, Parser.match_branches)
	}
	if kind in [.comma, .colon, .range] {
		invalid := p.events.start()
		p.report(.unexpected_token, .eof)
		p.bump()
		p.events.complete(invalid, .error)
		return p.queue(scoped, Parser.match_branches)
	}
	p.repeat(scoped, Parser.match_next)
	return p.queue(scoped.scope, Parser.match_branch)
}

fn (mut p Parser) match_branch(scope Scope) Dispatch {
	branch := p.events.start()
	scoped := Scoped{branch, scope}
	if p.current() == .kw_else {
		p.bump()
		return p.match_block(scoped)
	}
	patterns := p.events.start()
	return p.call(patterns, Parser.match_patterns, scoped, Parser.match_block)
}

fn (mut p Parser) match_block(scoped Scoped) Dispatch {
	node := Node{scoped.marker, .match_branch}
	if scoped.scope.site in [.file, .member] {
		return p.call(scoped.scope, Parser.comptime_body, node, Parser.finish)
	}
	return p.then(Parser.block, node, Parser.finish)
}

fn (mut p Parser) match_patterns(marker Marker) Dispatch {
	return p.then(Parser.match_pattern, marker, Parser.match_separator)
}

fn (mut p Parser) match_separator(marker Marker) Dispatch {
	if p.current() != .comma || p.line_break {
		return p.complete(marker, .match_patterns)
	}
	p.bump()
	return p.queue(marker, Parser.match_patterns)
}

fn (mut p Parser) match_pattern() Dispatch {
	expr := Expression{ rules: pattern_expression }
	return p.read(expr, Parser.expression, p.events.start(), Parser.match_range)
}

fn (mut p Parser) match_range(marker Marker, left Completed) Dispatch {
	node := Node{marker, .match_pattern}
	return p.call_with(true, Parser.range_tail, left, node, Parser.finish)
}

fn (mut p Parser) branch_boundary() bool {
	return match p.current() {
		.right_brace, .right_paren, .right_bracket, .eof { true }
		.interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) match_next(list Scoped, checkpoint Checkpoint) Dispatch {
	if !p.branch_boundary() {
		p.progress(checkpoint)
	}
	return p.queue(list, Parser.match_branches)
}
