module parser

import modules.syntax { Marker }

fn (mut p Parser) aggregate_bases(node Node) Dispatch {
	if !p.token_word(p.cursor, 'implements') {
		return p.aggregate_body(node)
	}
	if node.kind !in [.struct_declaration, .union_declaration] {
		p.report(.unexpected_token, .left_brace)
	}
	marker := p.events.start()
	p.bump()
	return p.call(marker, Parser.implements_items, node, Parser.aggregate_body)
}

fn (mut p Parser) implements_items(marker Marker) Dispatch {
	separator := Rule[Marker](Parser.implements_separator)
	return p.call(TypeMode.normal, Parser.parse_type, marker, separator)
}

fn (mut p Parser) implements_separator(marker Marker) Dispatch {
	if p.current() != .comma {
		return p.complete(marker, .implements_clause)
	}
	p.bump()
	return p.queue(marker, Parser.implements_items)
}
