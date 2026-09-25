module parser

import modules.syntax { Kind }

fn (mut p Parser) body(task Task) {
	if task.step == .statement_end {
		continued := task.kind == .assignment_statement && p.current() == .identifier
		if !continued {
			p.separator()
		}
		p.complete(task.marker, task.kind)
		return
	}
	match task.step {
		.block_items { p.block_items(task.marker) }
		.statement { p.statement() }
		.statement_value { p.statement_value(task) }
		.values, .value_end { p.values(task) }
		.assert_message { p.assert_message(task.marker) }
		.block_start { p.block() }
		.for_head { p.for_head(task) }
		.for_condition { p.for_condition(task.marker) }
		.for_update { p.for_update(task.marker) }
		.for_range { p.for_range(task.marker) }
		else {}
	}
}

fn (mut p Parser) block() {
	marker := p.start()
	if p.current() != .left_brace {
		p.expect(.left_brace)
		p.complete(marker, .block)
		return
	}
	p.bump()
	p.tasks << Task{ step: .block_items, marker: marker }
}

fn (mut p Parser) block_items(marker int) {
	if p.block_boundary() {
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
	current := p.current()
	if current == .left_brace && !p.map_literal_start() {
		p.block()
		return
	}
	marker := p.start()
	local_type := current in [.kw_struct, .kw_union, .kw_enum, .kw_type]
	if local_type && p.peek() == .identifier {
		p.file_declaration(marker)
		return
	}
	if current == .dollar && p.peek() in [.kw_if, .kw_for] {
		p.comptime_start(Task{ marker: marker })
		return
	}
	if current in [.directive, .semicolon] {
		p.bump()
		p.complete(marker, .directive)
		return
	}
	if current == .kw_for {
		p.for_statement(marker)
		return
	}
	if current == .kw_defer {
		p.defer_statement(marker)
		return
	}
	if current == .kw_assert {
		p.bump()
		p.tasks << Task{ step: .assert_message, marker: marker }
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	if current == .identifier && p.peek() == .colon {
		p.labeled_statement(marker)
		return
	}
	p.simple_statement(marker)
}

fn (mut p Parser) simple_statement(marker int) {
	current := p.current()
	mut kind := match current {
		.kw_return { Kind.return_statement }
		.kw_break { Kind.break_statement }
		.kw_continue { Kind.continue_statement }
		.kw_goto { Kind.goto_statement }
		.kw_mut, .kw_static, .kw_shared, .kw_atomic, .kw_volatile {
			Kind.local_declaration
		}
		.right_paren, .right_bracket, .comma, .colon, .range { Kind.error }
		.string_end, .interpolation_end { Kind.error }
		else { Kind.expression_statement }
	}
	if current == .kw_shared && p.peek() != .identifier {
		kind = .expression_statement
	}
	if kind in [.break_statement, .continue_statement, .goto_statement] {
		p.jump_statement(marker, kind)
		return
	}
	if kind == .error {
		p.report(.unexpected_token, .eof)
		p.bump()
		p.complete(marker, kind)
		return
	}
	if kind == .return_statement {
		p.bump()
	}
	if kind == .local_declaration {
		p.local_declaration(marker)
		return
	}
	step := match kind {
		.return_statement { Step.statement_end }
		else { Step.statement_value }
	}
	p.tasks << Task{ step: step, marker: marker, kind: kind, context: .line }
	ended := p.line_break || p.current() in [.right_brace, .semicolon, .eof]
	if kind == .return_statement && ended {
		return
	}
	p.tasks << Task{ step: .values, context: .line }
}

fn (mut p Parser) local_declaration(marker int) {
	for {
		current := p.current()
		modifier := current in [.kw_mut, .kw_static, .kw_volatile]
		if !modifier && current !in [.kw_shared, .kw_atomic] {
			break
		}
		p.bump()
	}
	finish := Task{
		step:    .statement_value
		marker:  marker
		kind:    .local_declaration
		context: .line
	}
	p.tasks << finish
	p.tasks << Task{ step: .values, context: .line }
}

fn (mut p Parser) values(task Task) {
	marker := if task.step == .values { p.start() } else { task.marker }
	boundary := task.context !in [.nested, .sql] && p.line_break
	ended := p.current() != .comma || boundary
	if task.step == .value_end && ended {
		p.complete(marker, .expression_list)
		return
	}
	if task.step == .value_end {
		p.bump()
	}
	if p.current() == .kw_mut {
		p.bump()
	}
	p.tasks << Task{ ...task, step: .value_end, marker: marker }
	p.tasks << Task{ step: .expression, context: task.context }
}

fn (mut p Parser) statement_value(task Task) {
	step := match task.context {
		.nested, .head { Step.complete }
		else { Step.statement_end }
	}
	if kind := p.assignment_kind() {
		p.bump()
		finish := Task{ ...task, step: step, kind: kind }
		p.tasks << finish
		p.tasks << Task{ step: .values, context: task.context }
		return
	}
	if task.kind == .local_declaration {
		p.expect(.declare)
	}
	p.tasks << Task{ ...task, step: step }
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
		.power_assign, .logical_and_assign, .logical_or_assign {
		}
		else { return none }
	}
	return Kind.assignment_statement
}

fn (mut p Parser) separator() {
	if p.current() in [.eof, .right_brace, .right_paren, .kw_else] {
		return
	}
	if p.current() == .semicolon || !p.line_break {
		p.expect(.semicolon)
	}
}

fn (mut p Parser) block_boundary() bool {
	if p.current() == .kw_type {
		return false
	}
	if p.current() in [.right_brace, .kw_else, .eof] {
		return true
	}
	local_kind := p.current() in [.kw_struct, .kw_union, .kw_enum, .kw_type]
	local_type := local_kind && p.peek() == .identifier
	return p.declaration_start() && !local_type
}
