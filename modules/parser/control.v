module parser

import modules.syntax { Kind }

fn (mut p Parser) if_expression(marker int) {
	p.bump()
	p.tasks << Task{ step: .if_condition, marker: marker }
	p.guard_operand()
}

fn (mut p Parser) if_condition(marker int) {
	if !p.line_break && p.current() == .comma {
		bindings := p.precede()
		p.tasks << Task{ step: .if_condition, marker: marker }
		p.tasks << Task{ step: .guard_names, marker: bindings }
		return
	}
	p.tasks << Task{ step: .if_else, marker: marker }
	p.tasks << Task{ step: .block_start }
	if p.line_break || p.current() != .declare {
		if p.events[p.last].kind in [.guard_bindings, .guard_binding] {
			p.expect(.declare)
		}
		return
	}
	guard := p.precede()
	p.bump()
	p.tasks << Task{ step: .complete, marker: guard, kind: .guard_expression }
	p.tasks << Task{ step: .expression, context: .head }
}

fn (mut p Parser) guard_operand() {
	if p.current() != .kw_mut {
		p.tasks << Task{ step: .expression, context: .head }
		return
	}
	marker := p.start()
	p.bump()
	p.tasks << Task{ step: .tail, context: .head }
	p.tasks << Task{ step: .complete, marker: marker, kind: .guard_binding }
	p.tasks << Task{ step: .expression, power: .sum, context: .head }
}

fn (mut p Parser) guard_names(marker int) {
	if p.line_break || p.current() != .comma {
		p.complete(marker, .guard_bindings)
		return
	}
	p.bump()
	p.tasks << Task{ step: .guard_names, marker: marker }
	p.guard_operand()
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
		p.tasks << Task{ step: .expression, context: .head }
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
		p.tasks << Task{ step: .expression, context: .head }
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
		step:    .statement_value
		marker:  update
		kind:    .expression_statement
		context: .head
	}
	p.tasks << value
	p.tasks << Task{ step: .values, context: .head }
}

fn (mut p Parser) for_range(marker int) {
	p.tasks << Task{ step: .complete, marker: marker, kind: .iterator_clause }
	p.range_expression(.range)
}

fn (mut p Parser) jump_statement(marker int, kind Kind) {
	p.bump()
	if !p.line_break && p.current() == .identifier {
		label := p.start()
		p.bump()
		p.complete(label, .label_reference)
	} else if kind == .goto_statement {
		p.report(.expected_token, .identifier)
		p.complete(p.start(), .missing)
	}
	p.separator()
	p.complete(marker, kind)
}

fn (mut p Parser) labeled_statement(marker int) {
	p.bump()
	p.bump()
	p.tasks << Task{ step: .complete, marker: marker, kind: .labeled_statement }
	p.tasks << Task{ step: .statement }
}
