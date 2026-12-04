module parser

import modules.lexer { Kind, Lexed }
import modules.syntax { Marker }

@[noinit]
struct TokenCursor {
mut:
	input  &Lexed @[required]
	cursor int
	next   int
	pairs  []int
}

fn (p &TokenCursor) current() lexer.Kind {
	return p.input.kinds[p.cursor]
}

fn (mut p TokenCursor) paired(index int) int {
	if p.pairs.len > 0 { return p.pairs[index] }
	opening := p.input.kinds[index]
	return p.closing(index, opening)
}

fn (mut p TokenCursor) closing(index int, opening Kind) int {
	kinds := p.input.kinds
	eof := kinds.len - 1
	end := opening.closer() or { panic('expected an opening token') }
	mut slot := index + 1
	for slot < eof {
		if p.input.control.checkpoint(slot) { return eof }
		kind := kinds[slot]
		if kind == end { return slot }
		bracket := end == .right_bracket && kind.is_bracket()
		if kind != opening && !bracket {
			slot++
			continue
		}
		if p.pairs.len == 0 {
			p.pairs = p.delimiter_pairs() or { return eof }
		}
		slot = p.pairs[slot] + 1
	}
	return eof
}

fn (p &TokenCursor) delimiter_pairs() ?[]int {
	input := p.input
	eof := input.kinds.len - 1
	mut pending := [256]int{init: eof}
	mut links := []int{len: input.kinds.len}
	links[eof] = eof
	for slot := eof - 1; slot >= 0; slot-- {
		if input.control.checkpoint(slot) { return none }
		kind := input.kinds[slot]
		end := kind.closer() or {
			links[slot] = pending[int(kind)]
			pending[int(kind)] = slot
			continue
		}
		close := pending[int(end)]
		links[slot] = close
		pending[int(end)] = links[close]
	}
	return links
}

fn (p &TokenCursor) significant_after(index int) int {
	mut next := int_min(index + 1, p.input.kinds.len - 1)
	mut kind := p.input.kinds[next]
	for kind.is_trivia() {
		next++
		kind = p.input.kinds[next]
	}
	return next
}

fn (p &TokenCursor) operator(index int) lexer.Kind {
	kind := p.input.kinds[index]
	if kind != .bang { return kind }
	next := p.input.kinds[index + 1]
	return if next in [.kw_in, .kw_is] { next } else { kind }
}

fn (mut p TokenCursor) peek() lexer.Kind {
	if p.next > p.cursor {
		return p.input.kinds[p.next]
	}
	p.next = p.significant_after(p.cursor)
	return p.input.kinds[p.next]
}

fn (mut p TokenCursor) declaration_start() bool {
	kind := p.current()
	if kind == .kw_module {
		next := p.next_on_line(p.cursor) or { return false }
		return next == .identifier
	}
	return match kind {
		.attribute_start { true }
		.kw_import, .kw_const, .kw_type, .kw_pub { true }
		.kw_enum, .kw_interface, .kw_global { true }
		.kw_struct, .kw_union { p.peek() != .left_brace }
		.kw_fn { p.peek() == .identifier }
		else { false }
	}
}

fn (p &TokenCursor) word(index int) string {
	if p.input.kinds[index] != .identifier { return '' }
	token := p.input.token(index)
	return p.input.source.substr_unsafe(token.start, token.end)
}

fn (p &TokenCursor) next_on_line(index int) ?lexer.Kind {
	if index + 1 >= p.input.kinds.len { return none }
	next := p.significant_after(index)
	kind := p.input.kinds[next]
	start := p.input.token(index).end
	end := p.input.token(next).start
	for offset in start .. end {
		if p.input.source[offset] in [`\n`, `\r`] {
			return none
		}
	}
	return kind
}

fn (mut p TokenCursor) block_boundary() bool {
	kind := p.current()
	if kind == .kw_type {
		return false
	}
	if kind in [.right_brace, .kw_else, .eof] {
		return true
	}
	local_kind := kind in [.kw_struct, .kw_union, .kw_enum]
	local_type := local_kind && p.peek() == .identifier
	return p.declaration_start() && !local_type
}

fn (mut p Parser) progress(cursor int) {
	if p.cursor != cursor || p.current() == .eof {
		return
	}
	marker := p.builder.start()
	p.report(.unexpected_token, .eof)
	p.bump()
	p.builder.complete(marker, .error)
}

fn (mut p Parser) operand_error(marker Marker, code DiagnosticCode) Dispatch {
	p.report(code, .eof)
	boundary := match p.current() {
		.eof, .right_paren, .right_bracket, .left_brace, .right_brace { true }
		.interpolation_end, .string_end, .kw_else { true }
		.comma, .semicolon, .colon { true }
		.kw_or, .range { code == .expected_expression }
		else { false }
	}
	if boundary { return p.complete(marker, .missing) }
	p.bump()
	return p.complete(marker, .error)
}
