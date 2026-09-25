module parser

import modules.syntax { Kind }

fn (mut p Parser) if_expression(marker int) Parsed {
	p.bump()
	return p.call(0, Parser.guard_operand, marker, Parser.if_condition)
}

fn (mut p Parser) if_condition(marker int, result Parsed) Parsed {
	if !result.present {
		panic('condition did not return a node')
	}
	condition := result
	if !p.line_break && p.current() == .comma {
		bindings := p.precede(condition)
		return p.call(bindings, Parser.guard_names, marker, Parser.if_condition)
	}
	if p.line_break || p.current() != .declare {
		if p.events[condition.index].kind in [.guard_bindings, .guard_binding] {
			p.expect(.declare)
		}
		return p.if_block(marker, Parsed{})
	}
	guard := Node{p.precede(condition), .guard_expression}
	p.bump()
	expr := Expression{ rules: head_expression }
	return p.wrapped(expr, Parser.expression, guard, marker, Parser.if_block)
}

fn (mut p Parser) if_block(marker int, _ Parsed) Parsed {
	return p.call(0, Parser.block, marker, Parser.if_else)
}

fn (mut p Parser) guard_operand(_ int, _ Parsed) Parsed {
	expr := Expression{ rules: head_expression }
	if p.current() != .kw_mut {
		return p.tail_call(expr, Parser.expression)
	}
	marker := p.start()
	p.bump()
	operand := Expression{Power.sum, head_expression}
	node := Node{marker, .guard_binding}
	return p.wrapped(operand, Parser.expression, node, expr, Parser.tail)
}

fn (mut p Parser) guard_names(marker int, _ Parsed) Parsed {
	if p.line_break || p.current() != .comma {
		return p.complete(marker, .guard_bindings)
	}
	p.bump()
	return p.call(0, Parser.guard_operand, marker, Parser.guard_names)
}

fn (mut p Parser) if_else(marker int, _ Parsed) Parsed {
	if p.current() != .kw_else {
		return p.complete(marker, .if_expression)
	}
	p.bump()
	node := Node{marker, .if_expression}
	if p.current() == .kw_if {
		return p.call(0, Parser.nested_if, node, Parser.finish)
	}
	return p.call(0, Parser.block, node, Parser.finish)
}

fn (mut p Parser) nested_if(_ int, _ Parsed) Parsed {
	return p.if_expression(p.start())
}

fn (mut p Parser) for_statement(marker int) Parsed {
	p.bump()
	node := Node{marker, .for_statement}
	return p.call(0, Parser.for_header, node, Parser.block_finish)
}

fn (mut p Parser) block_finish(node Node, _ Parsed) Parsed {
	return p.call(0, Parser.block, node, Parser.finish)
}

fn (mut p Parser) for_header(_ int, _ Parsed) Parsed {
	if p.current() == .left_brace {
		return Parsed{}
	}
	marker := p.start()
	if p.current() == .semicolon {
		return p.for_condition(marker, Parsed{})
	}
	expr := Expression{ rules: iterator_expression }
	return p.call(expr, Parser.values, marker, Parser.for_head)
}

fn (mut p Parser) for_head(marker int, result Parsed) Parsed {
	if !p.line_break && p.current() == .kw_in {
		p.bump()
		expr := Expression{ rules: head_expression }
		return p.call(expr, Parser.expression, marker, Parser.for_range)
	}
	if _ := p.assignment_kind() {
		if !result.present {
			panic('for initializer did not return a node')
		}
		left := result
		node := Node{p.precede(left), .expression_statement}
		statement := Statement{ node: node }
		return p.call(statement, Parser.statement_value, marker, Parser.for_condition)
	}
	if p.current() == .semicolon {
		return p.for_condition(marker, Parsed{})
	}
	return p.complete(marker, .condition_clause)
}

fn (mut p Parser) for_condition(marker int, _ Parsed) Parsed {
	p.expect(.semicolon)
	if p.current() == .semicolon {
		return p.for_update(marker, Parsed{})
	}
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.for_update)
}

fn (mut p Parser) for_update(marker int, _ Parsed) Parsed {
	p.expect(.semicolon)
	closing := p.current() in [.left_brace, .right_brace, .kw_else, .eof]
	if closing || p.declaration_start() {
		return p.complete(marker, .for_clause)
	}
	node := Node{marker, .for_clause}
	return p.call(0, Parser.for_assignment, node, Parser.finish)
}

fn (mut p Parser) for_assignment(_ int, _ Parsed) Parsed {
	node := Node{p.start(), .expression_statement}
	statement := Statement{node, head_expression, false}
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) for_range(marker int, result Parsed) Parsed {
	node := Node{marker, .iterator_clause}
	return p.call_with(false, Parser.range_tail, result, node, Parser.finish)
}

fn (mut p Parser) jump_statement(marker int, kind Kind) Parsed {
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
	return p.complete(marker, kind)
}

fn (mut p Parser) labeled_statement(marker int) Parsed {
	p.bump()
	p.bump()
	node := Node{marker, .labeled_statement}
	return p.call(0, Parser.statement, node, Parser.finish)
}
