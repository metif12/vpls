module parser

import modules.syntax { Marker }

fn (mut p Parser) builtin_expression(marker Marker) Dispatch {
	current := p.current()
	p.bump()
	typed := p.current() == .left_bracket
	introspection := current in [.kw_sizeof, .kw_typeof, .kw_isreftype]
	mode := TypeMode.normal
	if typed && introspection {
		p.bump()
		node := Node{p.events.start(), .type_argument}
		return p.wrap_then(mode, Parser.parse_type, node, marker, Parser.builtin_end)
	}
	p.expect(.left_paren)
	if current == .kw_offsetof {
		return p.call(mode, Parser.parse_type, marker, Parser.offset_field)
	}
	unambiguous := p.current() in [
		.left_bracket,
		.question,
		.kw_fn,
		.kw_shared,
		.kw_atomic,
	]
	container := p.current() == .identifier && p.type_head() != .named_type
	node := Node{marker, .builtin_expression}
	if current in [.kw_sizeof, .kw_isreftype] && (unambiguous || container) {
		return p.call(mode, Parser.parse_type, node, Parser.parentheses_end)
	}
	return p.call(Expression{}, Parser.expression, node, Parser.parentheses_end)
}

fn (mut p Parser) offset_field(marker Marker) Dispatch {
	p.expect(.comma)
	name := p.events.start()
	if p.current().is_keyword() && !p.declaration_start() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.events.complete(name, .name)
	p.expect(.right_paren)
	return p.complete(marker, .builtin_expression)
}

fn (mut p Parser) builtin_end(marker Marker) Dispatch {
	p.expect(.right_bracket)
	if p.current() == .left_paren {
		p.bump()
		p.expect(.right_paren)
	}
	return p.complete(marker, .builtin_expression)
}
