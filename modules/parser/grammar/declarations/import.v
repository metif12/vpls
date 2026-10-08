module parser

import modules.syntax { Marker }

fn (mut p Parser) import_declaration(marker Marker) Dispatch {
	p.bump()
	p.import_spec()
	return p.statement_end(Node{marker, .import_declaration})
}

fn (mut p Parser) import_spec() {
	marker := p.events.start()
	if !p.module_name() {
		p.events.complete(marker, .error)
		return
	}
	for p.current() == .dot {
		p.bump()
		if !p.module_name() {
			break
		}
	}
	if p.current() == .kw_as {
		alias := p.events.start()
		p.bump()
		p.expect(.identifier)
		p.events.complete(alias, .import_alias)
	}
	if p.current() == .left_brace {
		p.import_symbols()
	}
	p.events.complete(marker, .import_spec)
}

fn (mut p Parser) import_symbols() {
	marker := p.events.start()
	p.bump()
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

fn (mut p Parser) module_name() bool {
	boundary := p.line_break && p.declaration_start()
	word := p.current() == .identifier || p.current().is_keyword()
	if boundary || !word {
		p.expect(.identifier)
		return false
	}
	token := p.input.token(p.cursor)
	escaped := p.input.source[token.start] == `@`
	if escaped {
		p.report(.unexpected_token, .identifier)
	}
	p.bump()
	return !escaped
}
