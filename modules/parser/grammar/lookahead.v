module parser

import modules.syntax { Kind }

fn (p &TokenCursor) attributes_end() int {
	mut index := p.cursor
	for p.input.kinds[index] == .attribute_start {
		end := p.bracket_end(index)
		index = p.significant_after(end)
	}
	return index
}

fn (p &TokenCursor) outer_attributes() bool {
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

fn (p &TokenCursor) bracket_end(index int) int {
	opening := p.input.kinds[index]
	return p.input.closing(index + 1, opening)
}

fn (mut p TokenCursor) generic_before_literal() bool {
	end := p.bracket_end(p.cursor)
	next := p.significant_after(end)
	if p.input.kinds[next] != .left_brace {
		return p.input.kinds[next] in [.left_bracket, .left_paren]
	}
	first := p.significant_after(next)
	if p.input.kinds[first] == .right_brace { return true }
	return p.constructor_head(next)
}

fn (p &TokenCursor) type_head(index int) Kind {
	return match p.word(index) {
		'map' { Kind.map_type }
		'chan' { Kind.channel_type }
		'thread' { Kind.thread_type }
		else { Kind.named_type }
	}
}

fn (p &TokenCursor) definite_type(index int) bool {
	current := p.input.kinds[index]
	if current == .kw_shared {
		next := p.significant_after(index)
		if p.input.kinds[next] in [.ampersand, .logical_and] { return false }
		return next > index + 1 && p.type_operand_at(next)
	}
	return match current {
		.question, .kw_fn, .caret, .kw_atomic { true }
		.left_bracket { p.type_operand_at(index) }
		.identifier { p.type_head(index) != .named_type }
		else { false }
	}
}

fn (p &TokenCursor) type_operand_at(index int) bool {
	mut next := index
	for {
		kind := p.input.kinds[next]
		prefix := kind in [.bang, .question, .ampersand, .logical_and]
		if !prefix && kind != .left_bracket { break }
		if !prefix { next = p.bracket_end(next) }
		next = p.significant_after(next)
	}
	return match p.input.kinds[next] {
		.identifier, .kw_fn, .kw_shared, .kw_atomic, .kw_mut { true }
		.kw_struct, .kw_union, .left_paren, .kw_typeof, .caret { true }
		else { false }
	}
}

fn (mut p TokenCursor) constructor_head(open int) bool {
	first := p.significant_after(open)
	kind := p.input.kinds[first]
	if kind == .ellipsis { return true }
	next := p.significant_after(first)
	if kind.is_word() && p.input.kinds[next] == .colon {
		value := p.significant_after(next)
		return p.input.kinds[value] != .kw_for
	}
	attached := !p.input.kinds[open - 1].is_trivia()
	if !attached && kind != .right_brace { return false }
	end := if kind == .right_brace { first } else { p.closing_brace(open) }
	following := p.significant_after(end)
	after := p.input.kinds[following]
	binding := Binding.infix(p.operator(following))
	if after in [.left_brace, .dot] || binding != none {
		return attached || p.next_on_line(end) != none
	}
	postfix := after in [.left_bracket, .gated_left_bracket, .bang, .question]
	return attached && postfix && following == end + 1
}

fn (mut p TokenCursor) closing_brace(open int) int {
	if p.braces.len > 0 { return p.braces[open] }
	kinds := p.input.kinds
	eof := kinds.len - 1
	for i in open + 1 .. kinds.len {
		kind := kinds[i]
		if kind in [.right_brace, .eof] { return i }
		if kind == .left_brace { break }
		if p.input.control.checkpoint(i) { return eof }
	}
	p.braces = []int{len: kinds.len}
	p.braces[eof] = eof
	mut closing := eof
	for i := eof - 1; i >= 0; i-- {
		if p.input.control.checkpoint(i) { return eof }
		kind := kinds[i]
		if kind !in [.left_brace, .right_brace] { continue }
		p.braces[i] = closing
		closing = if kind == .right_brace { i } else { p.braces[closing] }
	}
	return p.braces[open]
}

fn (p &TokenCursor) map_literal_start() bool {
	first := p.significant_after(p.cursor)
	kind := p.input.kinds[first]
	if kind in [.string_start, .raw_string, .number, .dot] {
		return true
	}
	next := p.significant_after(first)
	return p.input.kinds[next] == .colon
}

fn (mut p TokenCursor) contextual_call() bool {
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
