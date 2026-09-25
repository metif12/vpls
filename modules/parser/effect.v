module parser

fn (mut p Parser) defer_statement(marker int) Parsed {
	p.bump()
	if p.current() == .left_paren {
		mode := p.start()
		p.bump()
		if p.current() == .identifier {
			p.report(.unexpected_token, .kw_fn)
			p.bump()
		} else if !p.declaration_start() {
			p.expect(.kw_fn)
		}
		p.expect(.right_paren)
		p.complete(mode, .defer_mode)
		for p.current() == .semicolon {
			p.bump()
		}
	}
	node := Node{marker, .defer_statement}
	return p.call(0, Parser.block, node, Parser.finish)
}

fn (mut p Parser) assert_message(marker int, _ Parsed) Parsed {
	node := Node{marker, .assert_statement}
	if p.line_break || p.current() != .comma {
		return p.statement_end(node, Parsed{})
	}
	p.bump()
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.expression, node, Parser.statement_end)
}
