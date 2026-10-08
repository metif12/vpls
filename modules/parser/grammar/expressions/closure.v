module parser

import modules.syntax { Marker }

fn (mut p Parser) function_expression(marker Marker) Dispatch {
	node := Node{marker, .function_expression}
	if p.current() == .left_bracket {
		p.closure_bindings()
	}
	return p.function_generics(node)
}

fn (mut p Parser) closure_bindings() {
	marker := p.events.start()
	p.bump()
	for !p.closure_boundary() {
		cursor := p.checkpoint()
		p.closure_binding()
		if p.closure_boundary() { break }
		p.expect(.comma)
		p.progress(cursor)
	}
	p.expect(.right_bracket)
	p.events.complete(marker, .closure_bindings)
}

fn (mut p Parser) closure_boundary() bool {
	return match p.current() {
		.left_paren, .right_paren, .right_bracket { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.eof, .semicolon, .colon, .kw_else, .kw_or { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) closure_binding() {
	marker := p.events.start()
	cursor := p.checkpoint()
	if p.current() == .kw_mut {
		p.bump()
	}
	shared := p.current() == .kw_shared && p.peek() == .identifier
	if shared || p.current() == .kw_atomic {
		p.bump()
	}
	named := p.current() in [.identifier, .kw_shared]
	if !named {
		p.expect(.identifier)
	}
	if named || p.cursor == cursor.index {
		p.bump()
	}
	p.events.complete(marker, .closure_binding)
}
