module parser

import modules.syntax { Kind }

fn (mut p Parser) type_expression() {
	marker := p.start()
	match p.current() {
		.identifier { p.type_name(marker) }
		.kw_nil, .kw_none {
			p.bump()
			p.complete(marker, .named_type)
		}
		.ampersand, .logical_and { p.type_prefix(marker, .reference_type) }
		.question { p.type_prefix(marker, .option_type) }
		.bang { p.type_prefix(marker, .result_type) }
		.kw_shared, .kw_atomic { p.type_prefix(marker, .modified_type) }
		.ellipsis { p.type_prefix(marker, .variadic_type) }
		.left_bracket { p.type_array(marker) }
		.left_paren, .kw_fn { p.type_parentheses(marker) }
		.kw_typeof {
			p.bump()
			p.expect(.left_paren)
			p.tasks << Task{ step: .typeof_end, marker: marker }
			p.tasks << Task{ step: .expression }
		}
		.eof, .comma, .right_paren, .right_bracket, .right_brace,
		.left_brace, .semicolon, .colon, .interpolation_end, .string_end {
			p.report(.expected_type, .eof)
			p.complete(marker, .missing)
		}
		else {
			p.report(.expected_type, .eof)
			p.bump()
			p.complete(marker, .error)
		}
	}
}

fn (mut p Parser) type_array(marker int) {
	p.bump()
	if p.current() == .right_bracket {
		p.type_prefix(marker, .array_type)
		return
	}
	p.tasks << Task{ step: .array_element, marker: marker }
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) type_parentheses(marker int) {
	mut list := Task{
		step:   .type_list
		marker: marker
		kind:   .parenthesized_type
	}
	if p.current() == .kw_fn {
		p.bump()
		p.tasks << Task{ step: .function_result, marker: marker }
		list = Task{
			...list
			marker: p.start()
			kind:   .parameter_list
		}
	}
	p.expect(.left_paren)
	p.tasks << list
}

fn (mut p Parser) type_prefix(marker int, kind Kind) {
	p.bump()
	optional := kind in [.option_type, .result_type, .thread_type]
	if optional && !p.type_start() {
		p.complete(marker, kind)
		return
	}
	p.tasks << Task{ step: .complete, marker: marker, kind: kind }
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) type_name(marker int) {
	token := p.input.token(p.cursor)
	word := unsafe { p.input.source.substr_unsafe(token.start, token.end) }
	match word {
		'map' {
			p.bump()
			p.expect(.left_bracket)
			p.tasks << Task{ step: .map_value, marker: marker }
			p.tasks << Task{ step: .type_expression }
			return
		}
		'chan' {
			p.type_prefix(marker, .channel_type)
			return
		}
		'thread' {
			p.type_prefix(marker, .thread_type)
			return
		}
		else {}
	}
	p.bump()
	kind := match p.current() {
		.dot { Kind.qualified_type }
		else { Kind.named_type }
	}
	p.type_qualification()
	p.complete(marker, kind)
	if p.current() != .left_bracket {
		return
	}
	generic := p.precede()
	p.bump()
	p.tasks << Task{ step: .type_list, marker: generic, kind: .generic_type }
}

fn (mut p Parser) type_qualification() {
	for p.current() == .dot {
		p.bump()
		p.expect(.identifier)
	}
}

fn (mut p Parser) type_element(task Task) {
	p.expect(.right_bracket)
	kind := match task.step {
		.array_element { Kind.fixed_array_type }
		else { Kind.map_type }
	}
	p.tasks << Task{ step: .complete, marker: task.marker, kind: kind }
	p.tasks << Task{ step: .type_expression }
}

fn (p &Parser) type_start() bool {
	return match p.current() {
		.identifier, .ampersand, .logical_and, .question, .bang,
		.left_bracket, .left_paren, .kw_fn, .kw_typeof,
		.kw_shared, .kw_atomic, .kw_nil, .kw_none, .ellipsis {
			true
		}
		else { false }
	}
}
