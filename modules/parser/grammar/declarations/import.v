module parser

import modules.syntax { Marker }

fn (mut p Parser) import_declaration(marker Marker) Dispatch {
	p.bump()
	p.import_spec()
	return p.statement_end(Node{marker, .import_declaration})
}

fn (mut p Parser) import_spec() {
	marker := p.events.start()
	if p.current() != .identifier {
		if p.current() == .eof || p.declaration_start() {
			p.expect(.identifier)
		} else {
			p.report(.unexpected_token, .identifier)
			p.bump()
		}
		p.events.complete(marker, .error)
		return
	}
	p.bump()
	p.type_qualification()
	if p.current() == .kw_as {
		alias := p.events.start()
		p.bump()
		p.expect(.identifier)
		p.events.complete(alias, .import_alias)
	}
	if p.current() == .left_brace {
		p.name_list(.import_symbols)
	}
	p.events.complete(marker, .import_spec)
}

fn (mut p Parser) import_symbols(marker Marker) {
	for {
		closing := p.current() in [.right_brace, .eof]
		boundary := p.line_break && p.declaration_start()
		if closing || (boundary && p.peek() == .identifier) {
			break
		}
		word := p.current() == .identifier || p.current().is_keyword()
		if !word {
			p.report(.unexpected_token, .identifier)
		}
		p.bump()
		if word && p.current() == .comma {
			p.bump()
		}
	}
	p.expect(.right_brace)
	p.events.complete(marker, .import_symbols)
}
