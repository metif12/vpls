module parser

fn (mut p Parser) builtin_expression(marker int) Parsed {
	current := p.current()
	p.bump()
	typed := p.current() == .left_bracket
	introspection := current in [.kw_sizeof, .kw_typeof, .kw_isreftype]
	if typed && introspection {
		p.bump()
		argument := Node{p.start(), .type_argument}
		return p.wrapped(TypeMode.normal, Parser.parse_type,
			argument, marker, Parser.builtin_type_end)
	}
	p.expect(.left_paren)
	if current == .kw_offsetof {
		return p.call(TypeMode.normal, Parser.parse_type, marker, Parser.offset_field)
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
		mode := TypeMode.normal
		return p.call(mode, Parser.parse_type, node, Parser.parentheses_end)
	}
	return p.call(Expression{}, Parser.expression, node, Parser.parentheses_end)
}

fn (mut p Parser) offset_field(marker int, _ Parsed) Parsed {
	p.expect(.comma)
	name := p.start()
	if p.current().is_keyword() && !p.declaration_start() {
		p.bump()
	} else {
		p.expect(.identifier)
	}
	p.complete(name, .name)
	p.expect(.right_paren)
	return p.complete(marker, .builtin_expression)
}

fn (mut p Parser) builtin_type_end(marker int, _ Parsed) Parsed {
	p.expect(.right_bracket)
	if p.current() == .left_paren {
		p.bump()
		p.expect(.right_paren)
	}
	return p.complete(marker, .builtin_expression)
}
