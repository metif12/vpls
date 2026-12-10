module parser

import modules.syntax { Kind }

enum AttributePlacement {
	leading
	trailing
}

fn (site AttributePlacement) resume(mut state Parser) Dispatch {
	if site == .trailing && state.line_break {
		return state.advance()
	}
	for site == .leading && state.current() == .semicolon {
		state.bump()
	}
	if state.current() != .attribute_start {
		return state.advance()
	}
	state.pending << site
	return Sequence{ marker: state.open(), kind: .attribute_list }
}

fn (mut p Parser) attribute_boundary(args bool) bool {
	current := p.current()
	keyword := !args && current.is_keyword()
	named := keyword && p.peek() in [
		.colon,
		.semicolon,
		.right_bracket,
		.left_paren,
	]
	if named {
		return false
	}
	return match current {
		.eof { true }
		.right_bracket, .right_paren { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.semicolon, .colon, .range { args }
		.kw_else, .kw_or { args }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) attribute_item(args bool) Dispatch {
	marker := p.builder.start()
	current := p.current()
	kind := if args { Kind.attribute_argument } else { Kind.attribute }
	node := Node{marker, kind}
	if !args && current == .kw_if {
		condition := Node{p.builder.start(), .attribute_condition}
		p.bump()
		p.pending << node
		return p.wrap(condition, Expression{})
	}
	identifier := current == .identifier
	named := if args {
		identifier && p.peek() == .colon
	} else {
		identifier || current.is_keyword()
	}
	literal := current in [.string_start, .raw_string, .number]
	if !named && !literal && !args {
		p.report(.unexpected_token, .identifier)
		p.bump()
		return p.complete(marker, kind)
	}
	if !named {
		return p.wrap(node, Expression{})
	}
	p.bump()
	if !args { p.type_qualification() }
	if p.take(.colon) { return p.wrap(node, Expression{}) }
	if p.current() != .left_paren { return p.complete(marker, kind) }
	p.pending << node
	return Sequence{ marker: p.open(), kind: .attribute_arguments }
}
