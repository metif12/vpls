module parser

fn (mut p Parser) defer_statement(marker int) {
	p.bump()
	finish := Task{
		step:   .complete
		marker: marker
		kind:   .defer_statement
	}
	p.tasks << finish
	p.tasks << Task{ step: .block_start }
	if p.current() != .left_paren {
		return
	}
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

fn (mut p Parser) assert_message(marker int) {
	finish := Task{
		step:   .statement_end
		marker: marker
		kind:   .assert_statement
	}
	p.tasks << finish
	if p.line_break || p.current() != .comma {
		return
	}
	p.bump()
	p.tasks << Task{ step: .expression, context: .line }
}
