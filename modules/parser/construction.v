module parser

import modules.syntax { Kind }

fn (mut p Parser) array_expression(marker int) Parsed {
	p.bump()
	return p.tail_call(Node{marker, .array_initializer}, Parser.array_items)
}

fn (mut p Parser) array_items(node Node, _ Parsed) Parsed {
	if p.array_boundary() {
		p.expect(.right_bracket)
		return p.array_suffix(node)
	}
	sequence := Sequence[Node]{node, p.cursor}
	return p.call(0, Parser.array_item, sequence, Parser.array_separator)
}

fn (mut p Parser) array_boundary() bool {
	return match p.current() {
		.right_bracket, .right_paren, .right_brace, .eof { true }
		.kw_else, .kw_or, .interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) array_separator(list Sequence[Node], _ Parsed) Parsed {
	if p.array_boundary() {
		p.expect(.right_bracket)
		return p.array_suffix(list.state)
	}
	if p.current() == .comma || !p.line_break {
		p.expect(.comma)
	}
	p.progress(list.cursor)
	node := Node{list.state.marker, .array_literal}
	return p.tail_call(node, Parser.array_items)
}

fn (mut p Parser) array_item(_ int, _ Parsed) Parsed {
	current := p.current()
	if current == .ellipsis {
		marker := p.start()
		p.bump()
		node := Node{marker, .update_expression}
		return p.call(Expression{}, Parser.expression, node, Parser.finish)
	}
	if current == .range {
		p.bump()
		return Parsed{}
	}
	if current in [.comma, .semicolon, .colon] {
		p.report(.expected_expression, .eof)
		p.bump()
		return Parsed{}
	}
	return p.tail_call(Expression{}, Parser.expression)
}

fn (mut p Parser) array_suffix(node Node) Parsed {
	mut typed := p.type_start() && p.current() !in [.bang, .left_paren]
	if p.current() == .left_bracket {
		typed = p.bracket_type_at(p.cursor)
	}
	if p.current() in [.ampersand, .logical_and] {
		previous := p.input.token(p.cursor - 1)
		typed = previous.kind == .right_bracket
	}
	if node.kind == .array_literal || p.line_break || !typed {
		return p.complete(node.marker, .array_literal)
	}
	return p.call(TypeMode.literal, Parser.parse_type, node, Parser.typed_value)
}

fn (mut p Parser) type_value(marker int) Parsed {
	kind := match p.type_head() {
		.map_type { Kind.map_expression }
		.channel_type { Kind.channel_expression }
		else { Kind.type_expression }
	}
	node := Node{marker, kind}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.typed_value)
}

fn (mut p Parser) typed_value(node Node, _ Parsed) Parsed {
	if p.current() == .left_brace {
		return p.construction(node, Parsed{})
	}
	if node.kind == .array_initializer && p.current() == .left_bracket {
		marker := p.start()
		p.bump()
		items := Node{marker, .array_literal}
		return p.call(items, Parser.array_items, node, Parser.finish)
	}
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) braced_expression(marker int) Parsed {
	first := p.peek()
	next := p.significant_after(p.next)
	query := first == .kw_if
		|| (first == .identifier && p.input.kinds[next] != .colon)
	kind := if query { Kind.query_expression } else { Kind.map_expression }
	return p.construction(Node{marker, kind}, Parsed{})
}

fn (mut p Parser) construction(node Node, _ Parsed) Parsed {
	body := p.start()
	p.expect(.left_brace)
	return p.call(Node{body, node.kind}, Parser.construct_items,
		node, Parser.finish)
}

fn (mut p Parser) construct_boundary() bool {
	current := p.current()
	word := current == .identifier || current.is_keyword()
	if word && p.peek() == .colon {
		return false
	}
	return match current {
		.right_brace, .right_bracket, .right_paren, .eof { true }
		.kw_else, .kw_or, .interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) construct_items(node Node, _ Parsed) Parsed {
	if p.construct_boundary() {
		p.expect(.right_brace)
		return p.complete(node.marker, .construction_body)
	}
	sequence := Sequence[Node]{node, p.cursor}
	return p.call(node, Parser.construct_item,
		sequence, Parser.construct_next)
}

fn (mut p Parser) construct_next(list Sequence[Node], _ Parsed) Parsed {
	if p.construct_boundary() {
		p.expect(.right_brace)
		return p.complete(list.state.marker, .construction_body)
	}
	current := p.current()
	word := current == .identifier || current.is_keyword()
	named := word && p.peek() == .colon
	if current in [.comma, .semicolon] {
		p.bump()
	} else if !p.line_break && !named {
		p.expect(.comma)
	}
	p.progress(list.cursor)
	return p.tail_call(list.state, Parser.construct_items)
}

fn (mut p Parser) construct_item(owner Node, _ Parsed) Parsed {
	marker := p.start()
	current := p.current()
	expr := Expression{ rules: field_expression }
	if current == .ellipsis {
		p.bump()
		node := Node{marker, .update_expression}
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	if current in [.comma, .colon, .semicolon, .range] {
		p.report(.expected_expression, .eof)
		p.bump()
		return p.complete(marker, .error)
	}
	word := current == .identifier || current.is_keyword()
	if word && p.peek() == .colon {
		p.bump()
		p.bump()
		kind := match owner.kind {
			.map_expression { Kind.map_entry }
			else { Kind.field_initializer }
		}
		return p.call(expr, Parser.expression, Node{marker, kind}, Parser.finish)
	}
	node := Node{marker, owner.kind}
	return p.call(expr, Parser.expression, node, Parser.entry_value)
}

fn (mut p Parser) entry_value(node Node, _ Parsed) Parsed {
	if p.current() != .colon {
		if node.kind == .map_expression {
			p.expect(.colon)
		}
		return p.complete(node.marker, .field_initializer)
	}
	p.bump()
	expr := Expression{ rules: field_expression }
	entry := Node{node.marker, .map_entry}
	return p.call(expr, Parser.expression, entry, Parser.finish)
}

fn (mut p Parser) definite_type() bool {
	match p.current() {
		.question, .kw_fn, .caret, .kw_shared, .kw_atomic { return true }
		.ampersand, .logical_and {
			index := p.significant_after(p.cursor)
			return p.input.kinds[index] in [.kw_fn, .left_bracket, .question]
		}
		.left_bracket { return p.bracket_type_at(p.cursor) }
		.identifier { return p.type_head() != .named_type }
		else { return false }
	}
}

fn (mut p Parser) anonymous_value(marker int) Parsed {
	brace := p.peek()
	first := p.significant_after(p.next)
	next := p.significant_after(first)
	first_kind := p.input.kinds[first]
	word := first_kind == .identifier || first_kind.is_keyword()
	typed := word && p.input.kinds[next] !in [.colon, .comma, .right_brace]
	if brace == .left_brace && typed && p.input.kinds[first] != .right_brace {
		return p.type_value(marker)
	}
	p.bump()
	return p.construction(Node{marker, .struct_expression}, Parsed{})
}
