module parser

fn (mut p Parser) lambda_expression(marker int) {
	finish := Task{ step: .complete, marker: marker, kind: .lambda_expression }
	p.tasks << finish
	p.tasks << Task{ step: .lambda_body }
	parameters := p.start()
	empty := p.current() == .logical_or
	p.bump()
	if empty {
		p.complete(parameters, .lambda_parameters)
		return
	}
	p.tasks << Task{ step: .lambda_first, marker: parameters }
}

fn (mut p Parser) lambda_parts(task Task) {
	current := p.current()
	body := task.step == .lambda_body
	if body && current == .left_brace {
		p.block()
		return
	}
	if body {
		p.tasks << Task{ step: .expression, context: .line }
		return
	}
	boundary := match current {
		.left_brace, .right_brace { true }
		.right_paren, .right_bracket { true }
		.interpolation_end, .string_end { true }
		.pipe, .eof, .semicolon, .kw_else { true }
		else { p.declaration_start() }
	}
	if current == .pipe && task.step == .lambda_names {
		p.expect(.identifier)
	}
	if boundary {
		p.expect(.pipe)
		p.complete(task.marker, .lambda_parameters)
		return
	}
	if task.step == .lambda_separator {
		p.expect(.comma)
		p.tasks << Task{ ...task, step: .lambda_names }
		return
	}
	marker := p.start()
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
	p.complete(marker, .lambda_parameter)
	p.tasks << Task{ ...task, step: .lambda_separator }
}
