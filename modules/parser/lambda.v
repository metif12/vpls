module parser

fn (mut p Parser) lambda_expression(marker int) Parsed {
	parameters := p.start()
	empty := p.current() == .logical_or
	p.bump()
	if empty {
		p.complete(parameters, .lambda_parameters)
	} else {
		p.lambda_parameters(parameters)
	}
	node := Node{marker, .lambda_expression}
	if p.current() == .left_brace {
		return p.call(0, Parser.block, node, Parser.finish)
	}
	expr := Expression{ rules: line_expression }
	return p.call(expr, Parser.expression, node, Parser.finish)
}

fn (mut p Parser) lambda_parameters(marker int) {
	mut required := false
	for !p.lambda_boundary() {
		item := p.start()
		current := p.current()
		if current == .kw_mut {
			p.bump()
		}
		named := p.current() == .identifier
		if !named {
			p.expect(.identifier)
		}
		if named || current != .kw_mut {
			p.bump()
		}
		p.complete(item, .lambda_parameter)
		required = false
		if p.lambda_boundary() {
			break
		}
		p.expect(.comma)
		required = true
	}
	if required && p.current() == .pipe {
		p.expect(.identifier)
	}
	p.expect(.pipe)
	p.complete(marker, .lambda_parameters)
}

fn (mut p Parser) lambda_boundary() bool {
	return match p.current() {
		.left_brace, .right_brace { true }
		.right_paren, .right_bracket { true }
		.interpolation_end, .string_end { true }
		.pipe, .eof, .semicolon, .kw_else { true }
		else { p.declaration_start() }
	}
}
