module parser

import modules.syntax

fn (mut p Parser) delimited(task Task) {
	if task.step == .interpolation_end && p.current() == .colon {
		p.tasks << Task{ ...task, step: .interpolation_close }
		p.format_spec()
		return
	}
	match task.step {
		.arguments, .argument_end { p.arguments(task) }
		.index_start { p.index_start(task.marker) }
		.index_end { p.index_end(task.marker) }
		.slice_end { p.slice_end(task.marker) }
		.string_parts { p.string_parts(task.marker) }
		.format_parts { p.format_parts(task.marker) }
		.parentheses_end {
			p.expect(.right_paren)
			p.complete(task.marker, task.kind)
		}
		.interpolation_end, .interpolation_close {
			p.expect(.interpolation_end)
			p.complete(task.marker, .interpolation)
		}
		else {}
	}
}

fn (mut p Parser) arguments(task Task) {
	marker := task.marker
	word := p.current() == .identifier || p.current().is_keyword()
	named_field := word && p.peek() == .colon
	closing := !named_field && match p.current() {
		.right_paren, .eof, .right_bracket, .right_brace { true }
		.kw_else, .kw_or { true }
		.interpolation_end, .string_end, .semicolon, .colon, .range { true }
		else { p.declaration_start() && p.current() != .kw_type }
	}
	if closing {
		p.expect(.right_paren)
		p.complete(marker, .call_expression)
		return
	}
	if task.step == .argument_end {
		if !p.line_break || !named_field {
			p.expect(.comma)
		}
		p.tasks << Task{ step: .arguments, marker: marker }
		return
	}
	p.tasks << Task{ step: .argument_end, marker: marker }
	if named_field {
		argument := p.start()
		p.bump()
		p.bump()
		p.tasks << Task{
			step:   .complete
			marker: argument
			kind:   .field_initializer
		}
		p.tasks << Task{ step: .expression }
		return
	}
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
	step := if p.definite_type() { Step.type_expression } else { Step.expression }
	p.tasks << Task{ step: step }
}

fn (mut p Parser) index_end(marker int) {
	if p.current() == .comma {
		p.bump()
		p.index_start(marker)
		return
	}
	if p.current() != .range {
		p.expect(.right_bracket)
		kind := match p.current() {
			.left_paren, .left_brace { syntax.Kind.bracket_application }
			else { syntax.Kind.index_expression }
		}
		p.complete(marker, kind)
		return
	}
	p.bump()
	p.tasks << Task{ step: .slice_end, marker: marker }
	if p.current() !in [.right_bracket, .comma] {
		p.tasks << Task{ step: .expression }
	}
}

fn (mut p Parser) format_spec() {
	marker := p.start()
	start := p.input.token(p.cursor).end
	mut index := p.cursor + 1
	mut depth := 0
	for p.input.kinds[index] != .eof {
		kind := p.input.kinds[index]
		if kind == .interpolation_end && depth == 0 {
			break
		}
		match kind {
			.interpolation_start { depth++ }
			.interpolation_end { depth-- }
			else {}
		}
		index++
	}
	end := p.input.token(index).start
	mut format := Format{
		input:  p.input
		cursor: start
		end:    end
		index:  p.cursor + 1
	}
	if !format.valid() {
		p.diagnostics << Diagnostic{.invalid_format, .eof, start, end}
	}
	p.bump()
	p.tasks << Task{ step: .format_parts, marker: marker }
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

fn (mut p Parser) slice_end(marker int) {
	if p.current() == .comma {
		p.bump()
		p.index_start(marker)
		return
	}
	p.expect(.right_bracket)
	p.complete(marker, .slice_expression)
}
