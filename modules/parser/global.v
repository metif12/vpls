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
	if p.global_boundary() {
		p.expect(.right_paren)
		p.complete(marker, .global_list)
		return
	}
	p.tasks << Task{ step: .global_items, marker: marker }
	current := p.current()
	if current == .semicolon {
		p.bump()
		return
	}
	named := current == .identifier || current.is_keyword()
	if current == .attribute_start || named {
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
	p.tasks << Task{ step: .global_binding, marker: marker }
	p.attribute_sequence(Task{ step: .attribute_sequence })
}

fn (mut p Parser) global_binding_at(marker int) {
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
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .global_binding
	}
	p.tasks << finish
	p.tasks << Task{ step: .attribute_sequence, context: .line }
	if !p.line_break && p.current() == .assign {
		p.initializer()
		return
	}
	p.tasks << Task{ step: .initializer }
	if p.line_break {
		p.report(.expected_type, .eof)
		missing := p.start()
		p.complete(missing, .missing)
		return
	}
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) global_boundary() bool {
	if p.outer_attributes() {
		return true
	}
	match p.current() {
		.right_paren, .right_brace, .right_bracket, .eof { return true }
		.kw_pub, .kw_const {}
		.attribute_start { return false }
		else { return p.declaration_start() }
	}
	return match p.peek() {
		.kw_module, .kw_import, .kw_type, .kw_global { true }
		.kw_fn, .kw_struct, .kw_union, .kw_enum, .kw_interface { true }
		else { false }
	}
}
