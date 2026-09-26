module parser

import modules.syntax { Completed, Marker }
import modules.lexer

struct TypeList {
	node       Node
	parameters ParameterNames
}

enum ParameterNames as u8 {
	named
	optional_names
}

fn (mut p Parser) type_list(list TypeList) Dispatch {
	if !p.type_list_boundary(list) {
		return p.type_items(list)
	}
	if list.node.kind !in [.parameter_list, .declaration_parameters] {
		p.report(.expected_type, .eof)
		p.events.complete(p.events.start(), .missing)
	}
	return p.close_type_list(list)
}

fn (mut p Parser) type_items(list TypeList) Dispatch {
	if p.type_list_boundary(list) {
		return p.close_type_list(list)
	}
	p.repeat(list, Parser.type_next)
	if list.node.kind in [.parameter_list, .declaration_parameters, .receiver] {
		return p.queue(list, Parser.type_parameter)
	}
	return p.queue(TypeMode.normal, Parser.parse_type)
}

fn (mut p Parser) type_next(list TypeList, checkpoint Checkpoint) Dispatch {
	if p.type_list_boundary(list) {
		return p.close_type_list(list)
	}
	if list.node.kind == .receiver {
		p.report(.unexpected_token, .right_paren)
	}
	p.expect(.comma)
	p.progress(checkpoint)
	return p.queue(list, Parser.type_items)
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

fn (mut p Parser) close_type_list(list TypeList) Dispatch {
	closing := if list.node.kind == .generic_type {
		lexer.Kind.right_bracket
	} else {
		lexer.Kind.right_paren
	}
	p.expect(closing)
	return p.complete(list.node.marker, list.node.kind)
}

fn (mut p Parser) type_parameter(list TypeList) Dispatch {
	if list.parameters == .named {
		return p.parameter_declaration()
	}
	marker := p.events.start()
	shared := p.current() in [.kw_shared, .kw_atomic] && p.peek() == .identifier
	if p.current() == .kw_mut || shared {
		p.bump()
	}
	array_name := p.current() == .identifier && p.peek() == .left_bracket
	if array_name && p.type_head() == .named_type && p.bracket_type_at(p.next) {
		binding := p.events.start()
		p.bump()
		candidate := p.events.complete(binding, .named_type)
		return p.parameter_end(marker, candidate)
	}
	return p.read(TypeMode.normal, Parser.parse_type, marker, Parser.parameter_end)
}

fn (mut p Parser) parameter_end(marker Marker, candidate Completed) Dispatch {
	previous := p.events.kind(candidate)
	first := p.events.first_token(candidate)
	named := previous == .named_type && first == .identifier
	has_type := !p.line_break && p.type_start()
	if !named || !has_type {
		return p.complete(marker, .parameter)
	}
	p.events.rename(candidate, .parameter_name)
	node := Node{marker, .parameter}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.finish)
}
