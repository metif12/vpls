module parser

import modules.syntax { Kind }

fn (mut p Parser) if_expression(marker int) {
	p.bump()
	p.tasks << Task{ step: .if_condition, marker: marker }
	p.tasks << Task{ step: .expression, context: .line }
}

fn (mut p Parser) if_condition(marker int) {
	p.tasks << Task{ step: .if_else, marker: marker }
	p.tasks << Task{ step: .block_start }
	if p.line_break || p.current() != .declare {
		return
	}
	guard := p.precede()
	p.bump()
	p.tasks << Task{ step: .complete, marker: guard, kind: .guard_expression }
	p.tasks << Task{ step: .expression, context: .line }
}

fn (mut p Parser) if_else(marker int) {
	if p.current() != .kw_else {
		p.complete(marker, .if_expression)
		return
	}
	p.bump()
	p.tasks << Task{ step: .complete, marker: marker, kind: .if_expression }
	if p.current() == .kw_if {
		nested := p.start()
		p.if_expression(nested)
		return
	}
	p.block()
}

fn (mut p Parser) for_statement(marker int) {
	p.bump()
	p.tasks << Task{ step: .complete, marker: marker, kind: .for_statement }
	p.tasks << Task{ step: .block_start }
	if p.current() == .left_brace {
		return
	}
	header := p.start()
	if p.current() == .semicolon {
		p.tasks << Task{ step: .for_condition, marker: header }
		return
	}
	p.tasks << Task{ step: .for_head, marker: header }
	p.tasks << Task{ step: .values, context: .iterator }
}

fn (mut p Parser) for_head(task Task) {
	if !p.line_break && p.current() == .kw_in {
		p.bump()
		p.tasks << Task{ ...task, step: .for_range }
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	if _ := p.assignment_kind() {
		initializer := p.precede()
		p.tasks << Task{ ...task, step: .for_condition }
		value := Task{ marker: initializer, kind: .expression_statement }
		p.statement_value(value)
		return
	}
	if p.current() == .semicolon {
		p.tasks << Task{ ...task, step: .for_condition }
		return
	}
	p.complete(task.marker, .condition_clause)
}

fn (mut p Parser) for_condition(marker int) {
	p.expect(.semicolon)
	p.tasks << Task{ step: .for_update, marker: marker }
	if p.current() != .semicolon {
		p.tasks << Task{ step: .expression, context: .line }
	}
}

fn (mut p Parser) for_update(marker int) {
	p.expect(.semicolon)
	p.tasks << Task{ step: .complete, marker: marker, kind: .for_clause }
	closing := p.current() in [.left_brace, .right_brace, .kw_else, .eof]
	if closing || p.declaration_start() {
		return
	}
	update := p.start()
	value := Task{
		step:   .statement_value
		marker: update
		kind:   .expression_statement
	}
	p.tasks << value
	p.tasks << Task{ step: .values }
}

fn (mut p Parser) for_range(marker int) {
	p.tasks << Task{ step: .complete, marker: marker, kind: .iterator_clause }
	if p.line_break || p.current() !in [.range, .ellipsis] {
		return
	}
	if p.current() == .ellipsis {
		p.report(.unexpected_token, .range)
	}
	range := p.precede()
	p.bump()
	p.tasks << Task{ step: .complete, marker: range, kind: .range_expression }
	p.tasks << Task{ step: .expression, context: .line }
}

fn (mut p Parser) jump_statement(marker int, kind Kind) {
	p.bump()
	if !p.line_break && p.current() == .identifier {
		label := p.start()
		p.bump()
		p.complete(label, .label_reference)
	}
	p.separator()
	p.complete(marker, kind)
}
