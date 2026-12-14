module parser

import modules.syntax { Marker }

fn (mut p Parser) import_declaration(marker Marker) Dispatch {
	p.bump()
	p.import_spec()
	return p.statement_end(Node{marker, .import_declaration})
}

fn (mut p Parser) import_spec() {
	marker := p.builder.start()
	if !p.module_name() {
		p.builder.complete(marker, .error)
		return
	}
	for p.take(.dot) {
		if !p.module_name() {
			break
		}
	}
	if p.current() == .kw_as {
		alias := p.open()
		p.expect(.identifier)
		p.builder.complete(alias, .import_alias)
	}
	if p.current() == .left_brace {
		p.import_symbols()
	}
	p.builder.complete(marker, .import_spec)
}

fn (mut p Parser) import_symbols() {
	marker := p.open()
	for {
		closing := p.current() in [.right_brace, .eof]
		boundary := p.line_break && p.declaration_start()
		if closing || (boundary && p.peek() == .identifier) {
			break
		}
		if p.current().is_word() {
			p.bump()
			p.take(.comma)
			continue
		}
		p.report(.unexpected_token, .identifier)
		error_node := p.open()
		p.builder.complete(error_node, .error)
	}
	p.expect(.right_brace)
	p.builder.complete(marker, .import_symbols)
}

fn (mut p Parser) module_name() bool {
	boundary := p.line_break && p.declaration_start()
	word := p.current().is_word()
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
