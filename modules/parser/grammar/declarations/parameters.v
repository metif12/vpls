module parser

import modules.syntax { Kind }

fn (mut p Parser) parameter_declaration() Dispatch {
	marker := p.events.start()
	node := Node{marker, .parameter}
	if p.current() == .ellipsis {
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
	}
	if p.current() in [.kw_mut, .kw_shared, .kw_atomic] {
		p.bump()
	}
	if p.current() == .identifier && p.peek() == .right_paren {
		return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
	}
	mut name := p.events.start()
	if p.current() == .kw_type {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	for p.current() == .comma {
		p.events.complete(name, .parameter_name)
		p.bump()
		name = p.events.start()
		p.expect(.identifier)
	}
	p.events.complete(name, .parameter_name)
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}

fn (mut p Parser) function_parameters(node Node) Dispatch {
	marker := p.events.start()
	p.expect(.left_paren)
	kind := if node.kind in [.foreign_function, .interface_method] {
		Kind.parameter_list
	} else {
		Kind.declaration_parameters
	}
	parameters := match node.kind {
		.function_expression { ParameterNames.optional_names }
		.foreign_function, .interface_method { .optional_names }
		else { ParameterNames.named }
	}
	list := TypeList{ node: Node{marker, kind}, parameters: parameters }
	return p.call(list, Parser.type_list, node, Parser.function_return)
}

fn (mut p Parser) generic_parameters() Dispatch {
	marker := p.events.start()
	p.expect(.left_bracket)
	list := TypeList{ node: Node{marker, .generic_parameters} }
	return p.queue(list, Parser.type_list)
}

fn (mut p Parser) generic_parameter() Dispatch {
	if p.current() == .caret {
		p.lifetime()
		return p.advance()
	}
	p.expect(.identifier)
	if p.line_break || !p.type_start() { return p.advance() }
	node := Node{p.events.start(), .type_constraint}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}
