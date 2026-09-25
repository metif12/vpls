module parser

import modules.syntax { Kind }

fn (mut p Parser) array_expression(marker int) {
	p.bump()
	p.tasks << Task{ step: .array_items, marker: marker }
}

fn (mut p Parser) array_items(task Task) {
	current := p.current()
	boundary := match current {
		.right_bracket, .right_paren, .right_brace, .eof { true }
		.kw_else, .kw_or, .interpolation_end, .string_end { true }
		else { false }
	}
	if boundary || p.declaration_start() {
		p.expect(.right_bracket)
		p.array_suffix(task)
		return
	}
	if task.step == .array_separator {
		if p.current() == .comma || !p.line_break {
			p.expect(.comma)
		}
		p.tasks << Task{ ...task, step: .array_items, kind: .array_literal }
		return
	}
	p.tasks << Task{ ...task, step: .array_separator }
	if current == .ellipsis {
		marker := p.start()
		p.bump()
		p.tasks << Task{ step: .complete, marker: marker, kind: .update_expression }
		p.tasks << Task{ step: .expression }
		return
	}
	if current == .range {
		p.bump()
		return
	}
	if current in [.comma, .semicolon, .colon] {
		p.report(.expected_expression, .eof)
		p.bump()
		return
	}
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) array_suffix(task Task) {
	mut typed := p.type_start() && p.current() !in [.bang, .left_paren]
	if p.current() == .left_bracket {
		typed = p.bracket_type_at(p.cursor)
	}
	if p.current() in [.ampersand, .logical_and] {
		previous := p.input.token(p.cursor - 1)
		typed = previous.kind == .right_bracket
	}
	if task.kind == .array_literal || p.line_break || !typed {
		p.complete(task.marker, .array_literal)
		return
	}
	p.tasks << Task{
		step:   .typed_value
		marker: task.marker
		kind:   .array_initializer
	}
	p.tasks << Task{ step: .type_expression, context: .type_literal }
}

fn (mut p Parser) type_value(marker int) {
	kind := match p.type_head() {
		.map_type { Kind.map_expression }
		.channel_type { Kind.channel_expression }
		else { Kind.type_expression }
	}
	p.tasks << Task{ step: .typed_value, marker: marker, kind: kind }
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) typed_value(task Task) {
	if p.current() == .left_brace {
		p.construction(task.marker, task.kind)
		return
	}
	if task.kind == .array_initializer && p.current() == .left_bracket {
		p.tasks << Task{ ...task, step: .complete }
		marker := p.start()
		p.bump()
		p.tasks << Task{
			step:   .array_items
			marker: marker
			kind:   .array_literal
		}
		return
	}
	p.complete(task.marker, task.kind)
}

fn (mut p Parser) braced_expression(marker int) {
	first := p.peek()
	next := p.significant_after(p.next)
	query := first == .kw_if
		|| (first == .identifier && p.input.kinds[next] != .colon)
	kind := if query { Kind.query_expression } else { Kind.map_expression }
	p.construction(marker, kind)
}

fn (mut p Parser) construction(marker int, kind Kind) {
	p.tasks << Task{ step: .complete, marker: marker, kind: kind }
	body := p.start()
	p.expect(.left_brace)
	p.tasks << Task{ step: .construction_items, marker: body, kind: kind }
}

fn (mut p Parser) construction_items(task Task) {
	current := p.current()
	boundary := match current {
		.right_brace, .right_bracket, .right_paren, .eof { true }
		.kw_else, .kw_or, .interpolation_end, .string_end { true }
		else { false }
	}
	word := current == .identifier || current.is_keyword()
	named_field := word && p.peek() == .colon
	if !named_field && (boundary || p.declaration_start()) {
		p.expect(.right_brace)
		p.complete(task.marker, .construction_body)
		return
	}
	if task.step == .construction_separator {
		if current in [.comma, .semicolon] {
			p.bump()
		} else if !p.line_break && !named_field {
			p.expect(.comma)
		}
		p.tasks << Task{ ...task, step: .construction_items }
		return
	}
	p.tasks << Task{ ...task, step: .construction_separator }
	marker := p.start()
	if current == .ellipsis {
		p.bump()
		p.tasks << Task{ step: .complete, marker: marker, kind: .update_expression }
		p.tasks << Task{ step: .expression, context: .field }
		return
	}
	if current in [.comma, .colon, .semicolon, .range] {
		p.report(.expected_expression, .eof)
		p.bump()
		p.complete(marker, .error)
		return
	}
	if named_field {
		p.bump()
		p.bump()
		kind := match task.kind {
			.map_expression { Kind.map_entry }
			else { Kind.field_initializer }
		}
		p.tasks << Task{ step: .complete, marker: marker, kind: kind }
		p.tasks << Task{ step: .expression, context: .field }
		return
	}
	p.tasks << Task{ step: .entry_value, marker: marker, kind: task.kind }
	p.tasks << Task{ step: .expression, context: .field }
}

fn (mut p Parser) entry_value(task Task) {
	if task.step == .entry_end {
		p.complete(task.marker, .map_entry)
		return
	}
	if p.current() != .colon {
		if task.kind == .map_expression {
			p.expect(.colon)
		}
		p.complete(task.marker, .field_initializer)
		return
	}
	p.bump()
	p.tasks << Task{ ...task, step: .entry_end }
	p.tasks << Task{ step: .expression, context: .field }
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

fn (mut p Parser) anonymous_value(marker int) {
	brace := p.peek()
	first := p.significant_after(p.next)
	next := p.significant_after(first)
	first_kind := p.input.kinds[first]
	word := first_kind == .identifier || first_kind.is_keyword()
	typed := word && p.input.kinds[next] !in [.colon, .comma, .right_brace]
	if brace == .left_brace && typed && p.input.kinds[first] != .right_brace {
		p.type_value(marker)
		return
	}
	p.bump()
	p.construction(marker, .struct_expression)
}
