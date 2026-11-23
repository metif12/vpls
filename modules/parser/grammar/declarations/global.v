module parser

import modules.syntax { Marker }

fn (mut p Parser) global_declaration(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .global_declaration}
	if p.current() != .left_paren {
		return p.wrap(node, Entry{Parser.global_binding})
	}
	marker_list := p.open()
	list := Sequence{ marker: marker_list, kind: .global_list }
	return p.then(list, node, Parser.statement_end)
}

fn (mut p Parser) global_binding() Dispatch {
	marker := p.builder.start()
	return p.then(AttributePlacement.leading, marker, Parser.global_binding_at)
}

fn (mut p Parser) global_binding_at(marker Marker) Dispatch {
	for p.current() in [.kw_pub, .kw_mut, .kw_const, .kw_volatile] {
		if p.global_boundary() {
			break
		}
		p.bump()
	}
	name := p.builder.start()
	for {
		word := p.current() == .identifier
		keyword := p.current().is_keyword() && !p.declaration_start()
		if word || keyword {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		if !p.take(.dot) { break }
	}
	p.builder.complete(name, .declaration_name)
	node := Node{marker, .global_binding}
	p.wait(node, Parser.statement_end)
	p.pending << AttributePlacement.trailing
	if !p.line_break && p.current() == .assign { return p.initializer() }
	if p.line_break {
		p.missing(.expected_type, .eof)
		return p.initializer()
	}
	p.pending << Entry{Parser.initializer}
	return TypeMode.normal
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
