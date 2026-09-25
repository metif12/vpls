module parser

import modules.lexer

fn (mut p Parser) type_items(task Task) {
	if p.type_list_end(task) {
		return
	}
	separator := task.step == .type_separator
	if separator && task.kind == .receiver {
		p.report(.unexpected_token, .right_paren)
	}
	if separator {
		p.expect(.comma)
		p.tasks << Task{ ...task, step: .type_items }
		return
	}
	item := match task.kind {
		.parameter_list, .declaration_parameters { Step.type_parameter }
		.receiver { Step.type_parameter }
		else { Step.type_expression }
	}
	p.tasks << Task{ ...task, step: .type_separator }
	p.tasks << Task{ step: item, kind: task.kind, context: task.context }
}

fn (mut p Parser) type_list_end(task Task) bool {
	closing := match task.kind {
		.generic_type { lexer.Kind.right_bracket }
		else { lexer.Kind.right_paren }
	}
	declared := task.kind == .declaration_parameters
	parameter_name := declared && p.current() == .kw_type
	declaration := p.declaration_start() && !parameter_name
	boundary := p.current() == closing || declaration
	ended := match p.current() {
		.eof, .right_paren, .right_bracket, .left_brace, .right_brace { true }
		.interpolation_end, .string_end, .semicolon, .colon { true }
		.kw_else { true }
		else { boundary }
	}
	if !ended {
		return false
	}
	required := task.kind !in [.parameter_list, .declaration_parameters]
	if boundary && task.step == .type_list && required {
		p.type_expression(Task{})
	}
	p.expect(closing)
	p.complete(task.marker, task.kind)
	return true
}

fn (mut p Parser) type_parameter(task Task) {
	if task.kind == .declaration_parameters && task.context != .signature {
		p.parameter_declaration()
		return
	}
	marker := p.start()
	shared := p.current() in [.kw_shared, .kw_atomic] && p.peek() == .identifier
	if p.current() == .kw_mut || shared {
		p.bump()
	}
	p.tasks << Task{ step: .parameter_end, marker: marker }
	array_name := p.current() == .identifier && p.peek() == .left_bracket
	if array_name && p.type_head() == .named_type && p.bracket_type_at(p.next) {
		binding := p.start()
		p.bump()
		p.complete(binding, .named_type)
		return
	}
	p.tasks << Task{ step: .type_expression }
}

fn (mut p Parser) parameter_end(marker int) {
	previous := p.events[p.last]
	first := p.events[p.last + 1]
	named := previous.kind == .named_type && first.token == .identifier
	has_type := !p.line_break && p.type_start()
	if !named || !has_type {
		p.complete(marker, .parameter)
		return
	}
	p.events[p.last].kind = .parameter_name
	p.tasks << Task{ step: .complete, marker: marker, kind: .parameter }
	p.tasks << Task{ step: .type_expression }
}
