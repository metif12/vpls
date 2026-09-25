module parser

import modules.lexer

struct TypeList {
	node       Node
	parameters ParameterNames
}

enum ParameterNames as u8 {
	named
	optional_names
}

fn (mut p Parser) type_list(list TypeList, _ Parsed) Parsed {
	if p.type_list_boundary(list) {
		required := list.node.kind !in [.parameter_list, .declaration_parameters]
		if required {
			p.report(.expected_type, .eof)
			p.complete(p.start(), .missing)
		}
		return p.close_type_list(list)
	}
	return p.type_items(list, Parsed{})
}

fn (mut p Parser) type_items(list TypeList, _ Parsed) Parsed {
	if p.type_list_boundary(list) {
		return p.close_type_list(list)
	}
	next := Sequence[TypeList]{list, p.cursor}
	if list.node.kind in [.parameter_list, .declaration_parameters, .receiver] {
		return p.call(list, Parser.type_parameter, next, Parser.type_next)
	}
	return p.call(TypeMode.normal, Parser.parse_type, next, Parser.type_next)
}

fn (mut p Parser) type_next(sequence Sequence[TypeList], _ Parsed) Parsed {
	list := sequence.state
	if p.type_list_boundary(list) {
		return p.close_type_list(list)
	}
	if list.node.kind == .receiver {
		p.report(.unexpected_token, .right_paren)
	}
	p.expect(.comma)
	p.progress(sequence.cursor)
	return p.tail_call(list, Parser.type_items)
}

fn (mut p Parser) type_list_boundary(list TypeList) bool {
	closing := if list.node.kind == .generic_type {
		lexer.Kind.right_bracket
	} else {
		lexer.Kind.right_paren
	}
	declared := list.node.kind == .declaration_parameters
	parameter_name := declared && p.current() == .kw_type
	declaration := p.declaration_start() && !parameter_name
	return match p.current() {
		.eof, .right_paren, .right_bracket, .left_brace, .right_brace { true }
		.interpolation_end, .string_end, .semicolon, .colon, .kw_else { true }
		else { p.current() == closing || declaration }
	}
}

fn (mut p Parser) close_type_list(list TypeList) Parsed {
	closing := if list.node.kind == .generic_type {
		lexer.Kind.right_bracket
	} else {
		lexer.Kind.right_paren
	}
	p.expect(closing)
	return p.complete(list.node.marker, list.node.kind)
}

fn (mut p Parser) type_parameter(list TypeList, _ Parsed) Parsed {
	if list.parameters == .named {
		return p.parameter_declaration()
	}
	marker := p.start()
	shared := p.current() in [.kw_shared, .kw_atomic] && p.peek() == .identifier
	if p.current() == .kw_mut || shared {
		p.bump()
	}
	array_name := p.current() == .identifier && p.peek() == .left_bracket
	if array_name && p.type_head() == .named_type && p.bracket_type_at(p.next) {
		binding := p.start()
		p.bump()
		candidate := p.complete(binding, .named_type)
		return p.parameter_end(marker, candidate)
	}
	return p.call(TypeMode.normal, Parser.parse_type, marker, Parser.parameter_end)
}

fn (mut p Parser) parameter_end(marker int, result Parsed) Parsed {
	if !result.present {
		panic('parameter type did not return a node')
	}
	candidate := result
	previous := p.events[candidate.index]
	first := p.events[candidate.index + 1]
	named := previous.kind == .named_type && first.token == .identifier
	has_type := !p.line_break && p.type_start()
	if !named || !has_type {
		return p.complete(marker, .parameter)
	}
	p.events[candidate.index].kind = .parameter_name
	node := Node{marker, .parameter}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}
