module parser

import modules.lexer { Kind, Lexed }
import modules.syntax { Marker }

@[noinit]
struct TokenCursor {
mut:
	input  &Lexed @[required]
	cursor int
	next   int
	pairs  map[int]int
	opens  []int
}

fn (p &TokenCursor) current() lexer.Kind {
	return p.input.kinds[p.cursor]
}

fn (mut p TokenCursor) paired(index int, virtual ?Kind) int {
	if end := p.pairs[index] { return end }
	kinds := p.input.kinds
	opening := virtual or { kinds[index] }
	close := opening.closer() or { panic('expected an opening token') }
	eof := kinds.len - 1
	p.opens.clear()
	p.opens << index
	for slot := index + 1; slot < eof; slot++ {
		if p.input.control.checkpoint(slot) { return eof }
		kind := kinds[slot]
		if kind == close {
			p.pairs[p.opens.pop()] = slot
			if p.opens.len == 0 { return slot }
			continue
		}
		bracket := close == .right_bracket && kind.is_bracket()
		if kind != opening && !bracket { continue }
		if end := p.pairs[slot] {
			slot = end
			continue
		}
		p.opens << slot
	}
	for open in p.opens { p.pairs[open] = eof }
	return eof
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
	gap := p.input.source.substr_unsafe(start, end)
	return if gap.contains_any('\r\n') { none } else { kind }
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
