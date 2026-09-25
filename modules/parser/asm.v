module parser

import modules.lexer
import modules.syntax { Kind }

fn (mut p Parser) assembly(marker int) Parsed {
	p.bump()
	if p.current() == .kw_goto {
		p.bump()
	}
	if p.current() == .kw_volatile {
		p.bump()
	}
	p.expect(.identifier)
	if p.current() == .minus {
		p.bump()
		p.expect(.number)
	}
	for p.current() == .identifier && !p.line_break {
		p.bump()
	}
	body := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(body, .asm_body)
		return p.complete(marker, .asm_expression)
	}
	p.bump()
	node := Node{marker, .asm_expression}
	return p.call(Node{body, .asm_body}, Parser.asm_items, node, Parser.finish)
}

fn (mut p Parser) asm_items(node Node, _ Parsed) Parsed {
	current := p.current()
	if current in [.right_brace, .eof] || p.declaration_start() {
		section := p.complete(node.marker, node.kind)
		p.expect(.right_brace)
		return section
	}
	if current == .semicolon {
		p.complete(node.marker, node.kind)
		section := p.start()
		p.bump()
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
		return p.tail_call(Node{section, kind}, Parser.asm_items)
	}
	marker := p.start()
	if node.kind in [.asm_outputs, .asm_inputs] {
		return p.call(marker, Parser.asm_constraint_start, node, Parser.asm_items)
	}
	if current in [.identifier, .number] && p.peek() == .colon {
		p.bump()
		p.bump()
		p.complete(marker, .asm_label)
		return p.tail_call(node, Parser.asm_items)
	}
	instruction := Node{marker, .asm_instruction}
	return p.call(instruction, Parser.asm_instruction, node, Parser.asm_items)
}

fn (mut p Parser) asm_instruction(node Node, _ Parsed) Parsed {
	if p.current() != .identifier {
		return p.call(0, Parser.asm_token, node, Parser.asm_line)
	}
	p.bump()
	for p.current() == .dot && !p.line_break {
		p.bump()
		if p.current().is_keyword() {
			p.bump()
		} else {
			p.expect(.identifier)
		}
	}
	return p.asm_line(node, Parsed{})
}

fn (mut p Parser) asm_line(node Node, _ Parsed) Parsed {
	boundary := p.current() in [.right_brace, .semicolon, .eof]
	if boundary || p.line_break {
		return p.complete(node.marker, node.kind)
	}
	if p.current() == .comma {
		p.bump()
		return p.tail_call(node, Parser.asm_line)
	}
	return p.call(p.start(), Parser.asm_operand, node, Parser.asm_line)
}

fn (mut p Parser) asm_operand(marker int, _ Parsed) Parsed {
	return p.call(0, Parser.asm_token, marker, Parser.asm_operand_end)
}

fn (mut p Parser) asm_operand_end(marker int, _ Parsed) Parsed {
	boundary := p.current() in [.right_brace, .semicolon, .eof, .comma]
	if !p.line_break && !boundary {
		return p.tail_call(marker, Parser.asm_operand)
	}
	operand := p.complete(marker, .asm_operand)
	if p.current() == .comma {
		p.bump()
		if p.current() in [.right_brace, .semicolon, .eof] {
			p.report(.expected_expression, .eof)
		}
	}
	return operand
}

fn (mut p Parser) asm_token(_ int, _ Parsed) Parsed {
	current := p.current()
	if current == .string_start {
		marker := p.start()
		p.bump()
		return p.tail_call(marker, Parser.string_parts)
	}
	if current in [.right_paren, .right_bracket] {
		p.report(.unexpected_token, .eof)
	}
	closing := match current {
		.left_paren { lexer.Kind.right_paren }
		.left_bracket { lexer.Kind.right_bracket }
		.left_brace { lexer.Kind.right_brace }
		else {
			p.bump()
			return Parsed{}
		}
	}
	marker := p.start()
	p.bump()
	return p.tail_call(Delimited{marker, closing}, Parser.asm_group)
}

fn (mut p Parser) asm_group(group Delimited, _ Parsed) Parsed {
	current := p.current()
	boundary := current in [.eof, .semicolon, .right_brace]
	outer := p.line_break && p.declaration_start()
	if current == group.closing || boundary || outer {
		p.expect(group.closing)
		return p.complete(group.marker, .asm_operand)
	}
	return p.call(0, Parser.asm_token, group, Parser.asm_group)
}

fn (mut p Parser) asm_constraint_start(marker int, _ Parsed) Parsed {
	current := p.current()
	if current in [.eof, .right_brace, .semicolon] {
		p.expect(.left_paren)
		return p.complete(marker, .asm_constraint)
	}
	if current == .left_paren {
		p.bump()
		expr := Expression{}
		return p.call(expr, Parser.expression, marker, Parser.asm_constraint_end)
	}
	return p.call(0, Parser.asm_token, marker, Parser.asm_constraint)
}

fn (mut p Parser) asm_constraint(marker int, _ Parsed) Parsed {
	if p.line_break {
		p.expect(.left_paren)
		return p.complete(marker, .asm_constraint)
	}
	return p.asm_constraint_start(marker, Parsed{})
}

fn (mut p Parser) asm_constraint_end(marker int, _ Parsed) Parsed {
	p.expect(.right_paren)
	if p.current() == .kw_as {
		p.bump()
		p.expect(.identifier)
	}
	return p.complete(marker, .asm_constraint)
}
