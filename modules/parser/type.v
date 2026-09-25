module parser

import modules.syntax { Kind }

fn (mut p Parser) type_task(task Task) {
	match task.step {
		.type_expression { p.type_expression(task) }
		.array_element, .map_value { p.type_element(task) }
		.type_list, .type_items, .type_separator { p.type_items(task) }
		.type_parameter { p.type_parameter(task) }
		.parameter_end { p.parameter_end(task.marker) }
		.lifetime_end { p.lifetime_end(task) }
		.typeof_end {
			p.expect(.right_paren)
			p.type_qualification()
			p.complete(task.marker, .typeof_type)
		}
		else {}
	}
}

fn (mut p Parser) type_expression(task Task) {
	marker := p.start()
	if p.current() == .caret {
		p.lifetime()
		p.tasks << Task{ ...task, step: .lifetime_end, marker: marker }
		return
	}
	if p.current() in [.kw_struct, .kw_union] && p.peek() == .left_brace {
		kind := match p.current() {
			.kw_struct { Kind.struct_type }
			else { Kind.union_type }
		}
		p.bump()
		body := Task{ step: .aggregate_body, marker: marker, kind: kind }
		p.aggregate_body(body)
		return
	}
	if p.declaration_start() {
		p.report(.expected_type, .eof)
		p.complete(marker, .missing)
		return
	}
	if p.current() == .dollar {
		p.bump()
		if p.current().is_keyword() || p.current() == .identifier {
			p.bump()
		} else {
			p.expect(.identifier)
		}
		p.complete(marker, .named_type)
		return
	}
	if p.current() == .identifier {
		p.type_name(marker, task.context)
		return
	}
	kind := match p.current() {
		.kw_nil, .kw_none { Kind.named_type }
		.ampersand, .logical_and { Kind.reference_type }
		.question { Kind.option_type }
		.bang { Kind.result_type }
		.kw_shared, .kw_atomic, .kw_mut { Kind.modified_type }
		.ellipsis { Kind.variadic_type }
		.left_bracket { Kind.array_type }
		.left_paren { Kind.parenthesized_type }
		.kw_fn { Kind.function_type }
		.kw_typeof { Kind.typeof_type }
		.eof, .comma, .semicolon, .colon, .kw_else { Kind.missing }
		.right_paren, .right_bracket { Kind.missing }
		.left_brace, .right_brace { Kind.missing }
		.interpolation_end, .string_end { Kind.missing }
		else { Kind.error }
	}
	if kind in [.missing, .error] {
		p.report(.expected_type, .eof)
	}
	if kind == .missing {
		p.complete(marker, kind)
		return
	}
	if kind in [.named_type, .error] {
		p.bump()
		p.complete(marker, kind)
		return
	}
	if kind == .array_type {
		p.type_array(marker, task.context)
		return
	}
	if kind in [.parenthesized_type, .function_type, .typeof_type] {
		p.type_parentheses(marker, kind)
		return
	}
	p.type_prefix(marker, kind, task.context)
}

fn (mut p Parser) type_array(marker int, context Context) {
	p.bump()
	if p.current() == .right_bracket {
		p.type_prefix(marker, .array_type, context)
		return
	}
	p.tasks << Task{ step: .array_element, marker: marker, context: context }
	if p.current() == .range {
		p.bump()
		return
	}
	p.tasks << Task{ step: .expression }
}

fn (mut p Parser) type_parentheses(marker int, kind Kind) {
	if kind == .typeof_type {
		p.bump()
		p.expect(.left_paren)
		p.tasks << Task{ step: .typeof_end, marker: marker }
		p.tasks << Task{ step: .expression }
		return
	}
	mut list_marker := marker
	mut list_kind := kind
	if kind == .function_type {
		p.bump()
		p.tasks << Task{ step: .function_return, marker: marker, kind: kind }
		list_marker = p.start()
		list_kind = .parameter_list
	}
	p.expect(.left_paren)
	p.tasks << Task{ step: .type_list, marker: list_marker, kind: list_kind }
}

fn (mut p Parser) type_prefix(marker int, kind Kind, context Context) {
	p.bump()
	optional := match kind {
		.option_type, .result_type { true }
		.thread_type, .channel_type, .variadic_type { true }
		else { false }
	}
	ended := p.line_break || p.declaration_start()
	if optional && (ended || !p.type_start()) {
		p.complete(marker, kind)
		return
	}
	p.tasks << Task{ step: .complete, marker: marker, kind: kind }
	p.tasks << Task{ step: .type_expression, context: context }
}

fn (p &Parser) type_head() Kind {
	token := p.input.token(p.cursor)
	word := unsafe { p.input.source.substr_unsafe(token.start, token.end) }
	return match word {
		'map' { Kind.map_type }
		'chan' { Kind.channel_type }
		'thread' { Kind.thread_type }
		else { Kind.named_type }
	}
}

fn (mut p Parser) type_name(marker int, context Context) {
	kind := p.type_head()
	if kind in [.channel_type, .thread_type] {
		p.type_prefix(marker, kind, context)
		return
	}
	p.bump()
	if kind == .map_type && p.current() != .left_bracket {
		p.complete(marker, .named_type)
		return
	}
	if kind == .map_type {
		p.expect(.left_bracket)
		p.tasks << Task{ step: .map_value, marker: marker }
		p.tasks << Task{ step: .type_expression }
		return
	}
	name := match p.current() {
		.dot { Kind.qualified_type }
		else { Kind.named_type }
	}
	p.type_qualification()
	p.complete(marker, name)
	if p.current() != .left_bracket {
		return
	}
	if context == .type_literal && !p.generic_before_literal() {
		return
	}
	generic := p.precede()
	p.bump()
	p.tasks << Task{ step: .type_list, marker: generic, kind: .generic_type }
}

fn (mut p Parser) type_qualification() {
	for p.current() == .dot {
		p.bump()
		if p.current().is_keyword() {
			p.bump()
		} else {
			p.expect(.identifier)
		}
	}
}

fn (mut p Parser) type_element(task Task) {
	p.expect(.right_bracket)
	kind := match task.step {
		.array_element { Kind.fixed_array_type }
		else { Kind.map_type }
	}
	p.tasks << Task{ step: .complete, marker: task.marker, kind: kind }
	p.tasks << Task{ step: .type_expression, context: task.context }
}

fn (p &Parser) type_start() bool {
	return match p.current() {
		.identifier, .ampersand, .logical_and, .question, .bang, .caret { true }
		.left_bracket, .left_paren, .kw_fn, .kw_typeof { true }
		.kw_shared, .kw_atomic, .kw_mut, .kw_nil, .kw_none, .ellipsis { true }
		.kw_struct, .kw_union { true }
		else { false }
	}
}
