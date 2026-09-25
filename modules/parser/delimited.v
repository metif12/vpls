module parser

fn (mut p Parser) arguments(task Task) {
	marker := task.marker
	closing := match p.current() {
		.right_paren, .eof, .right_bracket, .right_brace { true }
		.left_brace, .kw_else { true }
		.interpolation_end, .string_end, .semicolon, .colon, .range { true }
		else { p.declaration_start() }
	}
	if closing {
		p.expect(.right_paren)
		p.complete(marker, .call_expression)
		return
	}
	if task.step == .argument_end {
		p.expect(.comma)
		p.tasks << Task{ step: .arguments, marker: marker }
		return
	}
	p.tasks << Task{ step: .argument_end, marker: marker }
	shared := p.current() == .kw_shared && p.peek() == .identifier
	if shared || p.current() in [.kw_mut, .ellipsis] {
		argument := p.start()
		if p.current() != .ellipsis {
			p.bump()
		}
		if p.current() == .ellipsis {
			p.bump()
		}
		p.tasks << Task{ step: .complete, marker: argument, kind: .argument }
	}
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) index_start(marker int) {
	if p.current() == .range {
		p.index_end(marker)
		return
	}
	p.tasks << Task{ step: .index_end, marker: marker }
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) index_end(marker int) {
	if p.current() != .range {
		p.expect(.right_bracket)
		p.complete(marker, .index_expression)
		return
	}
	p.bump()
	p.tasks << Task{ step: .slice_end, marker: marker }
	if p.current() != .right_bracket {
		p.tasks << Task{ step: .expression }
	}
}

fn (mut p Parser) format_spec() {
	marker := p.start()
	mut depth := 0
	mut kind := p.current()
	mut finished := kind in [.eof, .interpolation_end]
	for !finished {
		opened := int(kind == .interpolation_start)
		closed := int(kind == .interpolation_end)
		depth += opened - closed
		p.bump()
		kind = p.current()
		boundary := kind == .interpolation_end && depth == 0
		finished = kind == .eof || boundary
	}
	p.complete(marker, .format_spec)
}

fn (mut p Parser) string_parts(marker int) {
	if p.current() in [.string_end, .eof] {
		p.expect(.string_end)
		p.complete(marker, .string_expression)
		return
	}
	p.tasks << Task{ step: .string_parts, marker: marker }
	if p.current() == .interpolation_start {
		nested := p.start()
		p.bump()
		p.tasks << Task{ step: .interpolation_end, marker: nested }
		p.tasks << Task{ step: .expression }
		return
	}
	if p.current() != .string_text {
		p.report(.unexpected_token, .string_end)
	}
	p.bump()
}
