module parser

fn (mut p Parser) arguments(task Task) {
	marker := task.marker
	match p.current() {
		.right_paren, .eof, .right_bracket, .right_brace,
		.interpolation_end, .string_end, .semicolon, .colon, .range {
			p.expect(.right_paren)
			p.complete(marker, .call_expression)
			return
		}
		else {}
	}
	if task.step == .argument_end {
		p.expect(.comma)
		p.tasks << Task{ step: .arguments, marker: marker }
		return
	}
	p.tasks << Task{ step: .argument_end, marker: marker }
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
	for p.current() != .eof {
		kind := p.current()
		if kind == .interpolation_end && depth == 0 {
			break
		}
		if kind == .interpolation_start {
			depth++
		} else if kind == .interpolation_end {
			depth--
		}
		p.bump()
	}
	p.complete(marker, .format_spec)
}

fn (mut p Parser) string_parts(marker int) {
	match p.current() {
		.string_end {
			p.bump()
			p.complete(marker, .string_expression)
		}
		.eof {
			p.expect(.string_end)
			p.complete(marker, .string_expression)
		}
		.interpolation_start {
			p.tasks << Task{ step: .string_parts, marker: marker }
			interpolation := p.start()
			p.bump()
			p.tasks << Task{ step: .interpolation_end, marker: interpolation }
			p.tasks << Task{ step: .expression }
		}
		else {
			if p.current() != .string_text {
				p.report(.unexpected_token, .string_end)
			}
			p.bump()
			p.tasks << Task{ step: .string_parts, marker: marker }
		}
	}
}
