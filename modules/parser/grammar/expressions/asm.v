module parser

import modules.syntax { Marker, Kind }
import modules.lexer

struct AsmGroup {
	marker  Marker @[required]
	closing ?lexer.Kind
}

fn (group AsmGroup) resume(mut state Parser) Dispatch {
	current := state.current()
	boundary := current in [.eof, .semicolon, .right_brace]
	if close := group.closing {
		outer := state.line_break && state.declaration_start()
		done := boundary || outer || current == close
		if !done { return state.wrap(group, Entry{Parser.asm_token}) }
		state.expect(close)
		return state.complete(group.marker, .asm_operand)
	}
	if !boundary && !state.line_break && current != .comma {
		return state.wrap(group, Entry{Parser.asm_token})
	}
	operand := state.builder.complete(group.marker, .asm_operand)
	comma := state.take(.comma)
	if comma && state.current() in [.right_brace, .semicolon, .eof] {
		state.report(.expected_expression, .eof)
	}
	return state.emit(operand)
}

fn (mut p Parser) assembly(marker Marker) Dispatch {
	p.bump()
	p.take(.kw_goto)
	p.take(.kw_volatile)
	p.expect(.identifier)
	if p.take(.minus) {
		p.expect(.number)
	}
	for p.current() == .identifier && !p.line_break {
		p.bump()
	}
	body := p.builder.start()
	if !p.expect(.left_brace) {
		p.builder.complete(body, .asm_body)
		return p.complete(marker, .asm_expression)
	}
	node := Node{marker, .asm_expression}
	items := Node{body, .asm_body}
	return p.wrap(node, Invocation[Node]{items, Parser.asm_items})
}

fn (mut p Parser) asm_items(node Node) Dispatch {
	current := p.current()
	if current in [.right_brace, .eof] || p.declaration_start() {
		section := p.builder.complete(node.marker, node.kind)
		p.expect(.right_brace)
		return p.emit(section)
	}
	if current == .semicolon {
		p.builder.complete(node.marker, node.kind)
		section := p.open()
		kind := match node.kind {
			.asm_body { Kind.asm_outputs }
			.asm_outputs { Kind.asm_inputs }
			.asm_inputs { Kind.asm_clobbers }
			.asm_clobbers { Kind.asm_labels }
			else { Kind.error }
		}
		if kind == .error {
			p.report(.unexpected_token, .right_brace)
		}
		return Invocation[Node]{Node{section, kind}, Parser.asm_items}
	}
	marker := p.builder.start()
	p.wait(node, Parser.asm_items)
	if node.kind in [.asm_outputs, .asm_inputs] {
		return p.asm_constraint_start(marker)
	}
	if current in [.identifier, .number] && p.peek() == .colon {
		p.bump()
		p.bump()
		return p.complete(marker, .asm_label)
	}
	instruction := Node{marker, .asm_instruction}
	if !p.take(.identifier) {
		return p.then(Entry{Parser.asm_token}, instruction, Parser.asm_line)
	}
	for p.current() == .dot && !p.line_break {
		p.bump()
		p.expect_word()
	}
	return p.asm_line(instruction)
}

fn (mut p Parser) asm_line(node Node) Dispatch {
	boundary := p.current() in [.right_brace, .semicolon, .eof]
	if boundary || p.line_break {
		return node.resume(mut p)
	}
	if p.take(.comma) {
		return Invocation[Node]{node, Parser.asm_line}
	}
	operand := AsmGroup{ marker: p.builder.start() }
	return p.then(operand, node, Parser.asm_line)
}

fn (mut p Parser) asm_token() Dispatch {
	current := p.current()
	if current == .string_start {
		marker := p.open()
		return Invocation[Marker]{marker, Parser.string_parts}
	}
	if current in [.right_paren, .right_bracket] {
		p.report(.unexpected_token, .eof)
	}
	if current !in [.left_paren, .left_bracket, .left_brace] {
		p.bump()
		return p.advance()
	}
	closing := current.closer() or { return p.advance() }
	marker := p.open()
	return AsmGroup{marker, closing}
}

fn (mut p Parser) asm_constraint_start(marker Marker) Dispatch {
	current := p.current()
	if current in [.eof, .right_brace, .semicolon] {
		p.expect(.left_paren)
		return p.complete(marker, .asm_constraint)
	}
	if current == .left_paren {
		p.bump()
		finish := Rule[Marker](Parser.asm_constraint_end)
		return p.then(Expression{}, marker, finish)
	}
	return p.then(Entry{Parser.asm_token}, marker, Parser.asm_constraint)
}

fn (mut p Parser) asm_constraint(marker Marker) Dispatch {
	if p.line_break {
		p.expect(.left_paren)
		return p.complete(marker, .asm_constraint)
	}
	return p.asm_constraint_start(marker)
}

fn (mut p Parser) asm_constraint_end(marker Marker) Dispatch {
	p.expect(.right_paren)
	if p.take(.kw_as) {
		p.expect(.identifier)
	}
	return p.complete(marker, .asm_constraint)
}
