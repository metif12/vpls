module parser

fn (p &Parser) attributes_end() int {
	mut index := p.cursor
	for p.input.kinds[index] == .attribute_start {
		end := p.bracket_end(index)
		index = p.significant_after(end)
	}
	return index
}

fn (p &Parser) outer_attributes() bool {
	if p.current() != .attribute_start {
		return false
	}
	index := p.attributes_end()
	match p.input.kinds[index] {
		.kw_type, .kw_module, .kw_const {}
		.kw_fn, .kw_struct, .kw_union, .kw_enum, .kw_interface { return true }
		.kw_global, .kw_import, .kw_pub { return true }
		else { return false }
	}
	name := p.significant_after(index)
	next := p.significant_after(name)
	return p.input.kinds[next] == .assign
}

fn (p &Parser) bracket_end(index int) int {
	opening := p.input.kinds[index]
	return p.input.closing(index + 1, opening)
}

fn (p &Parser) generic_before_literal() bool {
	end := p.bracket_end(p.cursor)
	next := p.significant_after(end)
	if p.input.kinds[next] != .left_brace {
		return p.input.kinds[next] in [.left_bracket, .left_paren]
	}
	first := p.significant_after(next)
	if p.input.kinds[first] == .right_brace { return true }
	return p.constructor_head(next)
}

fn (p &Parser) bracket_type_at(index int) bool {
	mut next := index
	mut kind := p.input.kinds[next]
	for (kind in [.left_bracket, .bang, .question, .ampersand, .logical_and]) {
		end := if kind == .left_bracket { p.bracket_end(next) } else { next }
		next = p.significant_after(end)
		kind = p.input.kinds[next]
	}
	return match kind {
		.identifier, .kw_fn, .kw_shared, .kw_atomic, .kw_mut { true }
		.kw_struct, .kw_union, .left_paren, .kw_typeof, .caret { true }
		else { false }
	}
}

fn (p &Parser) constructor_head(open int) bool {
	first := p.significant_after(open)
	next := p.significant_after(first)
	kind := p.input.kinds[first]
	if kind == .right_brace {
		kind_after := p.input.kinds[next]
		continued := kind_after in [.left_brace, .dot, .right_paren]
		return continued || Binding.infix(kind_after) != none
	}
	word := kind.is_word()
	if word && p.input.kinds[next] == .colon {
		value := p.significant_after(next)
		return p.input.kinds[value] != .kw_for
	}
	return kind == .ellipsis
}

fn (p &Parser) map_literal_start() bool {
	first := p.significant_after(p.cursor)
	kind := p.input.kinds[first]
	if kind in [.string_start, .raw_string, .number, .dot] {
		return true
	}
	next := p.significant_after(first)
	return p.input.kinds[next] == .colon
}

fn (mut p Parser) contextual_call() bool {
	if p.current() !in [.kw_select, .kw_lock, .kw_rlock, .kw_match] {
		return false
	}
	next := p.peek()
	if next !in [.left_bracket, .left_paren] {
		return false
	}
	end := p.bracket_end(p.next)
	following := p.significant_after(end)
	kind := p.input.kinds[following]
	return match next {
		.left_bracket { kind == .left_paren }
		else { kind != .left_brace }
	}
}
