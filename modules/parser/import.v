module parser

fn (mut p Parser) import_declaration(marker int) {
	p.bump()
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .import_declaration
	}
	p.tasks << finish
	p.import_spec()
}

fn (mut p Parser) import_spec() {
	marker := p.start()
	if p.current() != .identifier {
		if p.current() == .eof || p.declaration_start() {
			p.expect(.identifier)
		} else {
			p.report(.unexpected_token, .identifier)
			p.bump()
		}
		p.complete(marker, .error)
		return
	}
	p.bump()
	p.type_qualification()
	if p.current() == .kw_as {
		alias := p.start()
		p.bump()
		p.expect(.identifier)
		p.complete(alias, .import_alias)
	}
	finish := Task{ step: .complete, marker: marker, kind: .import_spec }
	p.tasks << finish
	if p.current() == .left_brace {
		p.name_list(.import_symbols)
	}
}

fn (mut p Parser) import_symbols(marker int) {
	closing := p.current() in [.right_brace, .eof]
	boundary := p.line_break && p.declaration_start()
	if closing || (boundary && p.peek() == .identifier) {
		p.expect(.right_brace)
		p.complete(marker, .import_symbols)
		return
	}
	word := p.current() == .identifier || p.current().is_keyword()
	if !word {
		p.report(.unexpected_token, .identifier)
	}
	p.bump()
	if word && p.current() == .comma {
		p.bump()
	}
	p.tasks << Task{ step: .import_symbols, marker: marker }
}
