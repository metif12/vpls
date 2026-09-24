module parser

fn (mut p Parser) global_declaration(marker int) {
	p.bump()
	grouped := p.current() == .left_paren
	step := if grouped { Step.statement_end } else { Step.complete }
	finish := Task{ step: step, marker: marker, kind: .global_declaration }
	p.tasks << finish
	if !grouped {
		p.global_binding()
		return
	}
	list := p.start()
	p.bump()
	p.tasks << Task{ step: .global_items, marker: list }
}

fn (mut p Parser) global_items(marker int) {
	current := p.current()
	if p.global_boundary() {
		p.expect(.right_paren)
		p.complete(marker, .global_list)
		return
	}
	p.tasks << Task{ step: .global_items, marker: marker }
	if current == .semicolon {
		p.bump()
		return
	}
	if current == .identifier || current.is_keyword() {
		p.global_binding()
		return
	}
	invalid := p.start()
	p.report(.unexpected_token, .identifier)
	p.bump()
	p.complete(invalid, .error)
}

fn (mut p Parser) global_binding() {
	marker := p.start()
	for p.current() in [.kw_pub, .kw_mut, .kw_const, .kw_volatile] {
		if p.global_boundary() {
			break
		}
		p.bump()
	}
	name := p.start()
	for {
		word := p.current() == .identifier
		keyword := p.current().is_keyword() && !p.declaration_start()
		if word || keyword {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		if p.current() != .dot {
			break
		}
		p.bump()
	}
	p.complete(name, .declaration_name)
	value := Task{ step: .initializer, marker: marker, kind: .global_binding }
	if !p.line_break && p.current() == .assign {
		p.initializer(value)
		return
	}
	p.tasks << value
	if p.line_break {
		p.report(.expected_type, .eof)
		missing := p.start()
		p.complete(missing, .missing)
		return
	}
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) global_boundary() bool {
	current := p.current()
	if current in [.right_paren, .right_brace, .right_bracket, .eof] {
		return true
	}
	if current in [.kw_pub, .kw_const] {
		return match p.peek() {
			.kw_fn, .kw_struct, .kw_union, .kw_enum, .kw_interface { true }
			.kw_module, .kw_import, .kw_type, .kw_global { true }
			else { false }
		}
	}
	return p.declaration_start()
}
