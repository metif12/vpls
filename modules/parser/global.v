module parser

fn (mut p Parser) global_declaration(marker int) Parsed {
	p.bump()
	node := Node{marker, .global_declaration}
	if p.current() != .left_paren {
		return p.call(0, Parser.global_binding, node, Parser.finish)
	}
	list := p.start()
	p.bump()
	return p.call(list, Parser.global_items, node, Parser.statement_end)
}

fn (mut p Parser) global_items(marker int, _ Parsed) Parsed {
	if p.global_boundary() {
		p.expect(.right_paren)
		return p.complete(marker, .global_list)
	}
	current := p.current()
	if current == .semicolon {
		p.bump()
		return p.tail_call(marker, Parser.global_items)
	}
	named := current == .identifier || current.is_keyword()
	if current == .attribute_start || named {
		sequence := Sequence[Node]{Node{marker, .global_list}, p.cursor}
		return p.call(0, Parser.global_binding, sequence, Parser.global_next)
	}
	invalid := p.start()
	p.report(.unexpected_token, .identifier)
	p.bump()
	p.complete(invalid, .error)
	return p.tail_call(marker, Parser.global_items)
}

fn (mut p Parser) global_next(list Sequence[Node], _ Parsed) Parsed {
	if !p.global_boundary() {
		p.progress(list.cursor)
	}
	return p.tail_call(list.state.marker, Parser.global_items)
}

fn (mut p Parser) global_binding(_ int, _ Parsed) Parsed {
	return p.call(false, Parser.attributes, p.start(), Parser.global_binding_at)
}

fn (mut p Parser) global_binding_at(marker int, _ Parsed) Parsed {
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
	node := Node{marker, .global_binding}
	if !p.line_break && p.current() == .assign {
		return p.global_initializer(node, Parsed{})
	}
	if p.line_break {
		p.report(.expected_type, .eof)
		p.complete(p.start(), .missing)
		return p.global_initializer(node, Parsed{})
	}
	mode := TypeMode.normal
	return p.call(mode, Parser.parse_type, node, Parser.global_initializer)
}

fn (mut p Parser) global_initializer(node Node, _ Parsed) Parsed {
	return p.call(0, Parser.initializer, node, Parser.global_attributes)
}

fn (mut p Parser) global_attributes(node Node, _ Parsed) Parsed {
	return p.call(true, Parser.attributes, node, Parser.statement_end)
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
