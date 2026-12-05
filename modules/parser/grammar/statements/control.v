module parser

import modules.syntax { Kind, Marker }

fn (mut p Parser) if_expression(marker Marker) Dispatch {
	p.bump()
	p.wait(marker, Parser.if_else)
	p.pending << Entry{Parser.block}
	p.wait(marker, Parser.if_condition)
	return p.guard_operand()
}

fn (mut p Parser) if_condition(marker Marker) Dispatch {
	condition := p.completed()
	if !p.line_break && p.current() == .comma {
		bindings := p.builder.precede(condition)
		series := Series{ marker: bindings, kind: .guard_bindings }
		return p.then(SeriesTail(series), marker, Parser.if_condition)
	}
	if p.line_break || p.current() != .declare {
		if condition.kind in [.guard_bindings, .guard_binding] {
			p.expect(.declare)
		}
		return p.advance()
	}
	guard := Node{p.builder.precede(condition), .guard_expression}
	p.bump()
	return p.wrap(guard, head_expr)
}

fn (mut p Parser) guard_operand() Dispatch {
	if p.current() != .kw_mut {
		return head_expr
	}
	marker := p.open()
	operand := Expression{Power.sum, head_expr.rules}
	p.pending << ExpressionTail(head_expr)
	return p.wrap(Node{marker, .guard_binding}, operand)
}

fn (mut p Parser) if_else(marker Marker) Dispatch {
	if !p.take(.kw_else) {
		return p.complete(marker, .if_expression)
	}
	node := Node{marker, .if_expression}
	if p.current() == .kw_if {
		p.pending << node
		return p.if_expression(p.builder.start())
	}
	return p.block_finish(node)
}

fn (mut p Parser) for_statement(outer Marker) Dispatch {
	p.bump()
	p.pending << Node{outer, .for_statement}
	p.pending << Entry{Parser.block}
	if p.current() == .left_brace {
		return p.advance()
	}
	marker := p.builder.start()
	if p.current() == .semicolon {
		return p.for_condition(marker)
	}
	head := Series{ ...p.values(head_expr), iterator: true }
	return p.then(head, marker, Parser.for_head)
}

fn (mut p Parser) for_head(marker Marker) Dispatch {
	left := p.completed()
	if !p.line_break && p.take(.kw_in) {
		p.pending << Node{marker, .iterator_clause}
		return p.wrap(RangeTail{head_expr, .iterator}, head_expr)
	}
	if _ := p.assignment_kind() {
		head := p.builder.precede(left)
		statement := Statement{ marker: head, kind: .expression_statement }
		return p.then(statement, marker, Parser.for_condition)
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
	return p.then(head_expr, marker, Parser.for_update)
}

fn (mut p Parser) for_update(marker Marker) Dispatch {
	p.expect(.semicolon)
	closing := p.current() in [.left_brace, .right_brace, .kw_else, .eof]
	if closing || p.declaration_start() {
		return p.complete(marker, .for_clause)
	}
	return p.wrap(Node{marker, .for_clause}, Entry{Parser.for_assignment})
}

fn (mut p Parser) for_assignment() Dispatch {
	marker := p.builder.start()
	step := Statement{marker, .expression_statement, head_expr.rules, false}
	return p.wrap(step, p.values(head_expr))
}

fn (mut p Parser) jump_statement(marker Marker, kind Kind) Dispatch {
	p.bump()
	if !p.line_break && p.current() == .identifier {
		label := p.open()
		p.builder.complete(label, .label_reference)
	} else if kind == .goto_statement {
		p.missing(.expected_token, .identifier)
	}
	p.separator()
	return p.complete(marker, kind)
}

fn (mut p Parser) labeled_statement(marker Marker) Dispatch {
	p.bump()
	p.bump()
	return p.wrap(Node{marker, .labeled_statement}, Entry{Parser.statement})
}

fn (mut p Parser) defer_statement(marker Marker) Dispatch {
	p.bump()
	if p.current() == .left_paren {
		mode := p.open()
		if p.current() == .identifier {
			p.report(.unexpected_token, .kw_fn)
			p.bump()
		} else if !p.declaration_start() {
			p.expect(.kw_fn)
		}
		p.expect(.right_paren)
		p.builder.complete(mode, .defer_mode)
		for p.current() == .semicolon {
			p.bump()
		}
	}
	node := Node{marker, .defer_statement}
	return p.block_finish(node)
}

fn (mut p Parser) assert_message(marker Marker) Dispatch {
	node := Node{marker, .assert_statement}
	if p.line_break || p.current() != .comma {
		return p.statement_end(node)
	}
	p.bump()
	return p.then(line_expr, node, Parser.statement_end)
}
