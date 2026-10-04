module parser

import modules.syntax { Completed, Marker, Kind }

fn (mut p Parser) if_expression(marker Marker) Dispatch {
	p.bump()
	return p.read_entry(Parser.guard_operand, marker, Parser.if_condition)
}

fn (mut p Parser) if_condition(marker Marker, condition Completed) Dispatch {
	if !p.line_break && p.current() == .comma {
		bindings := p.events.precede(condition)
		return p.read(bindings, Parser.guard_names, marker, Parser.if_condition)
	}
	if p.line_break || p.current() != .declare {
		if p.events.kind(condition) in [.guard_bindings, .guard_binding] {
			p.expect(.declare)
		}
		return p.if_block(marker)
	}
	guard := Node{p.events.precede(condition), .guard_expression}
	p.bump()
	expr := Expression{ rules: head_expression }
	return p.wrap_then(expr, Parser.expression, guard, marker, Parser.if_block)
}

fn (mut p Parser) if_block(marker Marker) Dispatch {
	return p.then(Parser.block, marker, Parser.if_else)
}

fn (mut p Parser) guard_operand() Dispatch {
	expr := Expression{ rules: head_expression }
	if p.current() != .kw_mut {
		return p.queue(expr, Parser.expression)
	}
	marker := p.events.start()
	p.bump()
	operand := Expression{Power.sum, head_expression}
	node := Node{marker, .guard_binding}
	return p.wrapped(operand, Parser.expression, node, expr, Parser.tail)
}

fn (mut p Parser) guard_names(marker Marker) Dispatch {
	if p.line_break || p.current() != .comma {
		return p.complete(marker, .guard_bindings)
	}
	p.bump()
	return p.then(Parser.guard_operand, marker, Parser.guard_names)
}

fn (mut p Parser) if_else(marker Marker) Dispatch {
	if p.current() != .kw_else {
		return p.complete(marker, .if_expression)
	}
	p.bump()
	node := Node{marker, .if_expression}
	if p.current() == .kw_if {
		return p.then(Parser.nested_if, node, Parser.finish)
	}
	return p.then(Parser.block, node, Parser.finish)
}

fn (mut p Parser) nested_if() Dispatch {
	return p.if_expression(p.events.start())
}

fn (mut p Parser) for_statement(marker Marker) Dispatch {
	p.bump()
	node := Node{marker, .for_statement}
	return p.then(Parser.for_header, node, Parser.block_finish)
}

fn (mut p Parser) block_finish(node Node) Dispatch {
	return p.then(Parser.block, node, Parser.finish)
}

fn (mut p Parser) for_header() Dispatch {
	if p.current() == .left_brace {
		return p.advance()
	}
	marker := p.events.start()
	if p.current() == .semicolon {
		return p.for_condition(marker)
	}
	expr := Expression{ rules: iterator_expression }
	return p.read(expr, Parser.values, marker, Parser.for_head)
}

fn (mut p Parser) for_head(marker Marker, left Completed) Dispatch {
	if !p.line_break && p.current() == .kw_in {
		p.bump()
		expr := Expression{ rules: head_expression }
		return p.read(expr, Parser.expression, marker, Parser.for_range)
	}
	if _ := p.assignment_kind() {
		node := Node{p.events.precede(left), .expression_statement}
		statement := Statement{ node: node }
		condition := Rule[Marker](Parser.for_condition)
		return p.call(statement, Parser.statement_value, marker, condition)
	}
	if p.current() == .semicolon {
		return p.for_condition(marker)
	}
	return p.complete(marker, .condition_clause)
}

fn (mut p Parser) for_condition(marker Marker) Dispatch {
	p.expect(.semicolon)
	if p.current() == .semicolon {
		return p.for_update(marker)
	}
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.expression, marker, Parser.for_update)
}

fn (mut p Parser) for_update(marker Marker) Dispatch {
	p.expect(.semicolon)
	closing := p.current() in [.left_brace, .right_brace, .kw_else, .eof]
	if closing || p.declaration_start() {
		return p.complete(marker, .for_clause)
	}
	node := Node{marker, .for_clause}
	return p.then(Parser.for_assignment, node, Parser.finish)
}

fn (mut p Parser) for_assignment() Dispatch {
	node := Node{p.events.start(), .expression_statement}
	statement := Statement{node, head_expression, false}
	expr := Expression{ rules: head_expression }
	return p.call(expr, Parser.values, statement, Parser.statement_value)
}

fn (mut p Parser) for_range(marker Marker, left Completed) Dispatch {
	node := Node{marker, .iterator_clause}
	return p.call_with(false, Parser.range_tail, left, node, Parser.finish)
}

fn (mut p Parser) jump_statement(marker Marker, kind Kind) Dispatch {
	p.bump()
	if !p.line_break && p.current() == .identifier {
		label := p.events.start()
		p.bump()
		p.events.complete(label, .label_reference)
	} else if kind == .goto_statement {
		p.report(.expected_token, .identifier)
		p.events.complete(p.events.start(), .missing)
	}
	p.separator()
	return p.complete(marker, kind)
}

fn (mut p Parser) labeled_statement(marker Marker) Dispatch {
	p.bump()
	p.bump()
	node := Node{marker, .labeled_statement}
	return p.then(Parser.statement, node, Parser.finish)
}
