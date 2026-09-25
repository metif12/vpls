module parser

fn (mut p Parser) aggregate_bases(node Node, _ Parsed) Parsed {
	if !p.token_word(p.cursor, 'implements') {
		return p.aggregate_body(node, Parsed{})
	}
	if node.kind !in [.struct_declaration, .union_declaration] {
		p.report(.unexpected_token, .left_brace)
	}
	marker := p.start()
	p.bump()
	return p.call(marker, Parser.implements_items, node, Parser.aggregate_body)
}

fn (mut p Parser) implements_items(marker int, _ Parsed) Parsed {
	return p.call(TypeMode.normal, Parser.parse_type,
		marker, Parser.implements_separator)
}

fn (mut p Parser) implements_separator(marker int, _ Parsed) Parsed {
	if p.current() != .comma {
		return p.complete(marker, .implements_clause)
	}
	p.bump()
	return p.tail_call(marker, Parser.implements_items)
}
