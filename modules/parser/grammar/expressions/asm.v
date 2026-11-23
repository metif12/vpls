module parser

import modules.syntax { Marker, Kind }
import modules.lexer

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
	if node.kind in [.asm_outputs, .asm_inputs] {
		items := Rule[Node](Parser.asm_items)
		constraint := Invocation[Marker]{marker, Parser.asm_constraint_start}
		return p.then(constraint, node, items)
	}
	if current in [.identifier, .number] && p.peek() == .colon {
		p.bump()
		p.bump()
		p.builder.complete(marker, .asm_label)
		return Invocation[Node]{node, Parser.asm_items}
	}
	instruction := Node{marker, .asm_instruction}
	parse_instruction := Invocation[Node]{instruction, Parser.asm_instruction}
	return p.then(parse_instruction, node, Parser.asm_items)
}

fn (mut p Parser) asm_instruction(node Node) Dispatch {
	if !p.take(.identifier) {
		return p.then(Entry{Parser.asm_token}, node, Parser.asm_line)
	}
	for p.current() == .dot && !p.line_break {
		p.bump()
		p.expect_word()
	}
	return p.asm_line(node)
}

fn (mut p Parser) asm_line(node Node) Dispatch {
	boundary := p.current() in [.right_brace, .semicolon, .eof]
	if boundary || p.line_break {
		return node.resume(mut p)
	}
	if p.take(.comma) {
		return Invocation[Node]{node, Parser.asm_line}
	}
	operand := Invocation[Marker]{p.builder.start(), Parser.asm_operand}
	return p.then(operand, node, Parser.asm_line)
}

fn (mut p Parser) asm_operand(marker Marker) Dispatch {
	return p.then(Entry{Parser.asm_token}, marker, Parser.asm_operand_end)
}

fn (mut p Parser) asm_operand_end(marker Marker) Dispatch {
	boundary := p.current() in [.right_brace, .semicolon, .eof, .comma]
	if !p.line_break && !boundary {
		return Invocation[Marker]{marker, Parser.asm_operand}
	}
	operand := p.builder.complete(marker, .asm_operand)
	if p.take(.comma) {
		if p.current() in [.right_brace, .semicolon, .eof] {
			p.report(.expected_expression, .eof)
		}
	}
	return p.emit(operand)
}

struct AsmGroup {
	marker  Marker @[required]
	closing lexer.Kind
}

fn (group AsmGroup) resume(mut p Parser) Dispatch {
	current := p.current()
	boundary := current in [.eof, .semicolon, .right_brace]
	outer := p.line_break && p.declaration_start()
	if current == group.closing || boundary || outer {
		p.expect(group.closing)
		return p.complete(group.marker, .asm_operand)
	}
	return p.wrap(group, Entry{Parser.asm_token})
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
