module parser

import modules.syntax { Kind }

fn (mut p Parser) body(task Task) {
	if task.step == .statement_end {
		p.separator()
		p.complete(task.marker, task.kind)
		return
	}
	match task.step {
		.block_items { p.block_items(task.marker) }
		.statement { p.statement() }
		.statement_value { p.statement_value(task) }
		.values, .value_end { p.values(task) }
		else {}
	}
}

fn (mut p Parser) block() {
	marker := p.start()
	p.expect(.left_brace)
	p.tasks << Task{ step: .block_items, marker: marker }
}

fn (mut p Parser) block_items(marker int) {
	if p.current() in [.right_brace, .eof] || p.declaration_start() {
		p.expect(.right_brace)
		p.complete(marker, .block)
		return
	}
	p.tasks << Task{ step: .block_items, marker: marker }
	if p.current() == .semicolon {
		p.bump()
		return
	}
	p.tasks << Task{ step: .statement }
}

fn (mut p Parser) statement() {
	if p.current() == .left_brace {
		p.block()
		return
	}
	marker := p.start()
	kind := match p.current() {
		.kw_return { Kind.return_statement }
		.kw_mut { Kind.local_declaration }
		.right_paren, .right_bracket, .comma, .colon, .range { Kind.error }
		.string_end, .interpolation_end { Kind.error }
		else { Kind.expression_statement }
	}
	if kind == .error {
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(marker, kind)
		return
	}
	if kind in [.return_statement, .local_declaration] {
		p.bump()
	}
	step := match kind {
		.return_statement { Step.statement_end }
		else { Step.statement_value }
	}
	p.tasks << Task{ step: step, marker: marker, kind: kind }
	ended := p.line_break || p.current() in [.right_brace, .semicolon, .eof]
	if kind == .return_statement && ended {
		return
	}
	p.tasks << Task{ step: .values }
}

fn (mut p Parser) values(task Task) {
	marker := if task.step == .values { p.start() } else { task.marker }
	ended := p.current() != .comma || p.line_break
	if task.step == .value_end && ended {
		p.complete(marker, .expression_list)
		return
	}
	if task.step == .value_end {
		p.bump()
	}
	p.tasks << Task{ step: .value_end, marker: marker }
	p.tasks << Task{ step: .expression, line: true }
}

fn (mut p Parser) statement_value(task Task) {
	if kind := p.assignment_kind() {
		p.bump()
		finish := Task{ ...task, step: .statement_end, kind: kind }
		p.tasks << finish
		p.tasks << Task{ step: .values }
		return
	}
	if task.kind == .local_declaration {
		p.expect(.declare)
	}
	p.tasks << Task{ ...task, step: .statement_end }
}

fn (p &Parser) assignment_kind() ?Kind {
	if p.line_break {
		return none
	}
	match p.current() {
		.declare { return Kind.local_declaration }
		.assign, .plus_assign, .minus_assign, .star_assign, .slash_assign,
		.percent_assign, .and_assign, .or_assign, .xor_assign,
		.left_shift_assign, .right_shift_assign, .unsigned_shift_assign,
		.power_assign {
		}
		else { return none }
	}
	return Kind.assignment_statement
}

fn (mut p Parser) separator() {
	if p.current() in [.eof, .right_brace, .right_paren] {
		return
	}
	if p.current() == .semicolon || !p.line_break {
		p.expect(.semicolon)
	}
}
