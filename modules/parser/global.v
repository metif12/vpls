module parser

import modules.syntax { Marker }

fn (mut p Parser) global_declaration(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .global_declaration}
	if p.current() != .left_paren {
		return p.then(Parser.global_binding, node, Parser.finish)
	}
	list := p.events.start()
	p.bump()
	return p.call(list, Parser.global_items, node, Parser.statement_end)
}

fn (mut p Parser) global_items(marker Marker) Dispatch {
	if p.global_boundary() {
		p.expect(.right_paren)
		return p.complete(marker, .global_list)
	}
	current := p.current()
	if current == .semicolon {
		p.bump()
		return p.queue(marker, Parser.global_items)
	}
	named := current == .identifier || current.is_keyword()
	if current == .attribute_start || named {
		p.repeat(Node{marker, .global_list}, Parser.global_next)
		return Dispatch{Parser.global_binding}
	}
	invalid := p.events.start()
	p.report(.unexpected_token, .identifier)
	p.bump()
	p.events.complete(invalid, .error)
	return p.queue(marker, Parser.global_items)
}

fn (mut p Parser) global_next(list Node, checkpoint Checkpoint) Dispatch {
	if !p.global_boundary() {
		p.progress(checkpoint)
	}
	return p.queue(list.marker, Parser.global_items)
}

fn (mut p Parser) global_binding() Dispatch {
	marker := p.events.start()
	return p.call(false, Parser.attributes, marker, Parser.global_binding_at)
}

fn (mut p Parser) global_binding_at(marker Marker) Dispatch {
	for p.current() in [.kw_pub, .kw_mut, .kw_const, .kw_volatile] {
		if p.global_boundary() {
			break
		}
		p.bump()
	}
	name := p.events.start()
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
	p.events.complete(name, .declaration_name)
	node := Node{marker, .global_binding}
	if !p.line_break && p.current() == .assign {
		return p.global_initializer(node)
	}
	if p.line_break {
		p.report(.expected_type, .eof)
		p.events.complete(p.events.start(), .missing)
		return p.global_initializer(node)
	}
	mode := TypeMode.normal
	return p.call(mode, Parser.parse_type, node, Parser.global_initializer)
}

fn (mut p Parser) global_initializer(node Node) Dispatch {
	return p.then(Parser.initializer, node, Parser.global_attributes)
}

fn (mut p Parser) global_attributes(node Node) Dispatch {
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
