module parser

import modules.syntax { Marker }

fn (mut p Parser) builtin_expression(marker Marker) Dispatch {
	current := p.current()
	p.bump()
	typed := p.current() == .left_bracket
	introspection := current in [.kw_sizeof, .kw_typeof, .kw_isreftype]
	if typed && introspection {
		p.bump()
		node := Node{p.builder.start(), .type_argument}
		p.wait(marker, Parser.builtin_end)
		return p.wrap(node, TypeMode.normal)
	}
	p.expect(.left_paren)
	if current == .kw_offsetof {
		return p.then(TypeMode.normal, marker, Parser.offset_field)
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
		return p.then(TypeMode.normal, node, Parser.delimiter_end)
	}
	return p.then(Expression{}, node, Parser.delimiter_end)
}

fn (mut p Parser) offset_field(marker Marker) Dispatch {
	p.expect(.comma)
	name := p.builder.start()
	if p.current().is_keyword() && !p.declaration_start() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.builder.complete(name, .name)
	p.expect(.right_paren)
	return p.complete(marker, .builtin_expression)
}

fn (mut p Parser) builtin_end(marker Marker) Dispatch {
	p.expect(.right_bracket)
	if p.take(.left_paren) {
		p.expect(.right_paren)
	}
	return p.complete(marker, .builtin_expression)
}
