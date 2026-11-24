module parser

import modules.syntax { Kind, Marker }

fn (mut p Parser) parameter_declaration() Dispatch {
	node := Node{p.builder.start(), .parameter}
	if p.current() == .ellipsis {
		return p.wrap(node, TypeMode.normal)
	}
	sharing := p.current() in [.kw_shared, .kw_atomic]
	modifier := p.current() == .kw_mut || (sharing && p.peek() == .identifier)
	if modifier {
		p.bump()
	}
	if p.current() == .identifier && p.peek() == .right_paren {
		return p.wrap(node, TypeMode.normal)
	}
	name := p.builder.start()
	if p.current() in [.kw_type, .kw_module, .kw_shared] {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.builder.complete(name, .parameter_name)
	for p.take(.comma) {
		next := p.builder.start()
		p.expect(.identifier)
		p.builder.complete(next, .parameter_name)
	}
	return p.wrap(node, TypeMode.normal)
}

fn (mut p Parser) function_parameters(node Node) Dispatch {
	marker := p.builder.start()
	p.expect(.left_paren)
	declared := node.kind in [.function_expression, .function_declaration]
	kind := if declared { Kind.declaration_parameters } else { .parameter_list }
	scope := Scope{ owner: node.kind }
	list := Sequence{ marker: marker, kind: kind, scope: scope }
	return p.then(list, node, Parser.function_return)
}

fn (mut p Parser) generic_parameters() Dispatch {
	marker := p.builder.start()
	p.expect(.left_bracket)
	return Sequence{ marker: marker, kind: .generic_parameters }
}

fn (mut p Parser) generic_parameter() Dispatch {
	if p.current() == .caret {
		p.lifetime()
		return p.advance()
	}
	parameter := Node{p.builder.start(), .generic_parameter}
	p.expect(.identifier)
	if p.line_break || !p.type_start() { return parameter.resume(mut p) }
	return p.wrap(parameter, TypeMode.normal)
}

fn (mut p Parser) type_parameter() Dispatch {
	marker := p.builder.start()
	modifier := match p.current() {
		.kw_mut { true }
		.kw_shared, .kw_atomic { p.peek() == .identifier }
		else { false }
	}
	if modifier {
		p.bump()
	}
	array_name := p.current() == .identifier && p.peek() == .left_bracket
	if array_name && p.type_head() == .named_type && p.bracket_type_at(p.next) {
		binding := p.open()
		candidate := p.builder.complete(binding, .named_type)
		p.result = candidate
		return p.parameter_end(marker)
	}
	return p.then(TypeMode.normal, marker, Parser.parameter_end)
}

fn (mut p Parser) parameter_end(marker Marker) Dispatch {
	candidate := p.completed()
	previous := p.builder.kind(candidate)
	first := p.builder.first_token(candidate)
	named := previous == .named_type && first == .identifier
	has_type := !p.line_break && p.type_start()
	if !named || !has_type {
		return p.complete(marker, .parameter)
	}
	p.builder.rename(candidate, .parameter_name)
	return p.wrap(Node{marker, .parameter}, TypeMode.normal)
}
