module parser

import modules.syntax { Kind }

fn (mut p Parser) name_list(kind Kind) Parsed {
	marker := p.start()
	p.bump()
	if kind == .import_symbols {
		return p.import_symbols(marker)
	}
	if p.current() == .right_bracket && kind != .closure_bindings {
		p.expect(.identifier)
	}
	for !p.names_boundary() {
		cursor := p.cursor
		if kind == .closure_bindings {
			p.closure_binding()
		} else if p.current() == .caret {
			p.lifetime()
		} else if p.current() == .identifier {
			p.bump()
		} else {
			p.report(.unexpected_token, .identifier)
			p.bump()
		}
		if p.names_boundary() {
			break
		}
		p.expect(.comma)
		p.progress(cursor)
	}
	p.expect(.right_bracket)
	return p.complete(marker, kind)
}

fn (mut p Parser) names_boundary() bool {
	return match p.current() {
		.left_paren, .right_paren, .right_bracket { true }
		.left_brace, .right_brace { true }
		.string_end, .interpolation_end { true }
		.eof, .semicolon, .colon, .kw_else, .kw_or { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) closure_binding() {
	marker := p.start()
	cursor := p.cursor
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
	if named || p.cursor == cursor {
		p.bump()
	}
	p.complete(marker, .closure_binding)
}
