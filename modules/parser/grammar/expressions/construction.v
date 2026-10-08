module parser

import modules.syntax { Marker, Kind }

fn (mut p Parser) array_expression(marker Marker) Dispatch {
	p.bump()
	return p.queue(Node{marker, .array_initializer}, Parser.array_items)
}

fn (mut p Parser) array_items(node Node) Dispatch {
	if p.array_boundary() {
		p.expect(.right_bracket)
		return p.array_suffix(node)
	}
	p.repeat(node, Parser.array_separator)
	return Dispatch{Parser.array_item}
}

fn (mut p Parser) array_boundary() bool {
	return match p.current() {
		.right_bracket, .right_paren, .right_brace, .eof { true }
		.kw_else, .kw_or, .interpolation_end, .string_end { true }
		else { p.declaration_start() }
	}
}

fn (mut p Parser) array_separator(list Node, checkpoint Checkpoint) Dispatch {
	if p.array_boundary() {
		p.expect(.right_bracket)
		return p.array_suffix(list)
	}
	if p.current() == .comma || !p.line_break {
		p.expect(.comma)
	}
	p.progress(checkpoint)
	node := Node{list.marker, .array_literal}
	return p.queue(node, Parser.array_items)
}

fn (mut p Parser) array_item() Dispatch {
	current := p.current()
	expr := Expression{ rules: line_expression }
	if current == .ellipsis {
		marker := p.events.start()
		p.bump()
		node := Node{marker, .update_expression}
		return p.call(expr, Parser.expression, node, Parser.finish)
	}
	if current == .range {
		p.bump()
		return p.advance()
	}
	if current in [.comma, .semicolon, .colon] {
		p.report(.expected_expression, .eof)
		p.bump()
		return p.advance()
	}
	return p.queue(expr, Parser.expression)
}

fn (mut p Parser) array_suffix(node Node) Dispatch {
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

fn (mut p Parser) type_value(marker Marker) Dispatch {
	kind := match p.type_head() {
		.map_type { Kind.map_expression }
		.channel_type { Kind.channel_expression }
		else { Kind.type_expression }
	}
	node := Node{marker, kind}
	return p.call(TypeMode.normal, Parser.parse_type, node, Parser.typed_value)
}

fn (mut p Parser) typed_value(node Node) Dispatch {
	if p.current() == .left_brace {
		return p.construction(node)
	}
	if node.kind == .array_initializer && p.current() == .left_bracket {
		marker := p.events.start()
		p.bump()
		items := Node{marker, .array_literal}
		return p.call(items, Parser.array_items, node, Parser.finish)
	}
	return p.complete(node.marker, node.kind)
}

fn (mut p Parser) braced_expression(marker Marker) Dispatch {
	first := p.peek()
	next := p.significant_after(p.next)
	query := match first {
		.kw_if { true }
		.identifier { p.input.kinds[next] != .colon }
		else { false }
	}
	kind := if query { Kind.query_expression } else { Kind.map_expression }
	return p.construction(Node{marker, kind})
}

fn (mut p Parser) construction(node Node) Dispatch {
	body := p.events.start()
	p.expect(.left_brace)
	fields := Node{body, node.kind}
	return p.call(fields, Parser.construct_items, node, Parser.finish)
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

fn (mut p Parser) construct_items(node Node) Dispatch {
	if p.construct_boundary() {
		p.expect(.right_brace)
		return p.complete(node.marker, .construction_body)
	}
	p.repeat(node, Parser.construct_next)
	return p.queue(node, Parser.construct_item)
}

fn (mut p Parser) construct_next(list Node, checkpoint Checkpoint) Dispatch {
	if p.construct_boundary() {
		p.expect(.right_brace)
		return p.complete(list.marker, .construction_body)
	}
	current := p.current()
	word := current == .identifier || current.is_keyword()
	named := word && p.peek() == .colon
	if current in [.comma, .semicolon] {
		p.bump()
	} else if !p.line_break && !named {
		p.expect(.comma)
	}
	p.progress(checkpoint)
	return p.queue(list, Parser.construct_items)
}

fn (mut p Parser) construct_item(owner Node) Dispatch {
	marker := p.events.start()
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
		entry := Node{marker, kind}
		return p.call(expr, Parser.expression, entry, Parser.finish)
	}
	node := Node{marker, owner.kind}
	return p.call(expr, Parser.expression, node, Parser.entry_value)
}

fn (mut p Parser) entry_value(node Node) Dispatch {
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

fn (mut p Parser) anonymous_value(marker Marker) Dispatch {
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
	return p.construction(Node{marker, .struct_expression})
}
