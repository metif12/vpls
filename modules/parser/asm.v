module parser

import modules.lexer
import modules.syntax { Kind }

fn (mut p Parser) asm_task(task Task) {
	match task.step {
		.asm_items { p.asm_items(task) }
		.asm_line { p.asm_line(task) }
		.asm_operand_end { p.asm_operand_end(task.marker) }
		.asm_parens, .asm_brackets, .asm_braces { p.asm_group(task) }
		.asm_constraint, .asm_constraint_end { p.asm_constraint(task) }
		else {}
	}
}

fn (mut p Parser) assembly(marker int) {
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
	p.tasks << Task{ step: .complete, marker: marker, kind: .asm_expression }
	body := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(body, .asm_body)
		return
	}
	p.bump()
	p.tasks << Task{ step: .asm_items, marker: body, kind: .asm_body }
}

fn (mut p Parser) asm_items(task Task) {
	current := p.current()
	if current in [.right_brace, .eof] || p.declaration_start() {
		p.complete(task.marker, task.kind)
		p.expect(.right_brace)
		return
	}
	if current == .semicolon {
		p.complete(task.marker, task.kind)
		section := p.start()
		p.bump()
		kind := match task.kind {
			.asm_body { Kind.asm_outputs }
			.asm_outputs { Kind.asm_inputs }
			.asm_inputs { Kind.asm_clobbers }
			.asm_clobbers { Kind.asm_labels }
			else { Kind.error }
		}
		if kind == .error {
			p.report(.unexpected_token, .right_brace)
		}
		p.tasks << Task{ ...task, marker: section, kind: kind }
		return
	}
	p.tasks << task
	marker := p.start()
	if task.kind in [.asm_outputs, .asm_inputs] {
		p.tasks << Task{ step: .asm_constraint, marker: marker }
		return
	}
	if current in [.identifier, .number] && p.peek() == .colon {
		p.bump()
		p.bump()
		p.complete(marker, .asm_label)
		return
	}
	p.tasks << Task{ step: .asm_line, marker: marker, kind: .asm_instruction }
	if current != .identifier {
		p.asm_token()
		return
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
}

fn (mut p Parser) asm_line(task Task) {
	boundary := p.current() in [.right_brace, .semicolon, .eof]
	if boundary || p.line_break {
		p.complete(task.marker, task.kind)
		return
	}
	p.tasks << task
	if p.current() == .comma {
		p.bump()
		return
	}
	operand := p.start()
	p.tasks << Task{ step: .asm_operand_end, marker: operand }
	p.asm_token()
}

fn (mut p Parser) asm_operand_end(marker int) {
	boundary := p.current() in [.right_brace, .semicolon, .eof, .comma]
	if !p.line_break && !boundary {
		p.tasks << Task{ step: .asm_operand_end, marker: marker }
		p.asm_token()
		return
	}
	p.complete(marker, .asm_operand)
	if p.current() != .comma {
		return
	}
	p.bump()
	if p.current() in [.right_brace, .semicolon, .eof] {
		p.report(.expected_expression, .eof)
	}
}

fn (mut p Parser) asm_token() {
	current := p.current()
	if current == .string_start {
		marker := p.start()
		p.bump()
		p.tasks << Task{ step: .string_parts, marker: marker }
		return
	}
	if current in [.right_paren, .right_bracket] {
		p.report(.unexpected_token, .eof)
	}
	step := match current {
		.left_paren { Step.asm_parens }
		.left_bracket { Step.asm_brackets }
		.left_brace { Step.asm_braces }
		else {
			p.bump()
			return
		}
	}
	marker := p.start()
	p.bump()
	p.tasks << Task{ step: step, marker: marker }
}

fn (mut p Parser) asm_group(task Task) {
	closing := match task.step {
		.asm_parens { lexer.Kind.right_paren }
		.asm_brackets { lexer.Kind.right_bracket }
		else { lexer.Kind.right_brace }
	}
	current := p.current()
	boundary := current in [.eof, .semicolon, .right_brace]
	if current == closing || boundary || (p.line_break && p.declaration_start()) {
		p.expect(closing)
		p.complete(task.marker, .asm_operand)
		return
	}
	p.tasks << Task{ ...task, context: .line }
	p.asm_token()
}

fn (mut p Parser) asm_constraint(task Task) {
	if task.step == .asm_constraint_end {
		p.expect(.right_paren)
		if p.current() == .kw_as {
			p.bump()
			p.expect(.identifier)
		}
		p.complete(task.marker, .asm_constraint)
		return
	}
	current := p.current()
	boundary := current in [.eof, .right_brace, .semicolon]
	line_end := task.context == .line && p.line_break
	if boundary || line_end {
		p.expect(.left_paren)
		p.complete(task.marker, .asm_constraint)
		return
	}
	if current == .left_paren {
		p.bump()
		p.tasks << Task{ ...task, step: .asm_constraint_end }
		p.tasks << Task{ step: .expression }
		return
	}
	p.tasks << Task{ ...task, context: .line }
	p.asm_token()
}
