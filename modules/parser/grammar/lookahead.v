module parser

import modules.lexer

fn (p &Parser) significant_after(index int) int {
	mut next := int_min(index + 1, p.input.kinds.len - 1)
	mut kind := p.input.kinds[next]
	for kind.is_trivia() {
		next++
		kind = p.input.kinds[next]
	}
	return next
}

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
	parentheses := p.input.kinds[index] == .left_paren
	closing := if parentheses {
		lexer.Kind.right_paren
	} else {
		lexer.Kind.right_bracket
	}
	last := p.input.kinds.len - 1
	mut cursor := index
	mut depth := 1
	for cursor < last && depth > 0 {
		cursor++
		kind := p.input.kinds[cursor]
		bracket := kind in [.left_bracket, .gated_left_bracket, .attribute_start]
		opening := if parentheses { kind == .left_paren } else { bracket }
		depth += int(opening) - int(kind == closing)
	}
	return cursor
}

fn (p &Parser) generic_before_literal() bool {
	end := p.bracket_end(p.cursor)
	next := p.significant_after(end)
	return p.input.kinds[next] in [.left_bracket, .left_brace, .left_paren]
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

fn (p &Parser) constructor_head() bool {
	first := p.significant_after(p.cursor)
	next := p.significant_after(first)
	kind := p.input.kinds[first]
	if kind == .right_brace {
		kind_after := p.input.kinds[next]
		continued := kind_after in [.left_brace, .dot, .right_paren]
		return continued || Binding.infix(kind_after) != none
	}
	word := kind == .identifier || kind.is_keyword()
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
